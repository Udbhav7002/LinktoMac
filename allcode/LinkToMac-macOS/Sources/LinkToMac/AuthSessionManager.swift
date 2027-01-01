import AppKit
import Foundation
import Network
import Security

struct AuthUserProfile: Codable, Equatable {
    let uid: String
    let email: String?
    let displayName: String?
    let photoUrl: String?
}

struct AccountDeviceSummary: Identifiable, Equatable {
    let id: String
    let displayName: String
    let platform: String
    let model: String
    let appVersion: String
    let lastSeenAt: String
}

@MainActor
final class AuthSessionManager: ObservableObject {
    static let shared = AuthSessionManager()

    @Published private(set) var currentUser: AuthUserProfile?
    @Published private(set) var accountDevices: [AccountDeviceSummary] = []
    @Published private(set) var isBusy = false
    @Published var errorMessage = ""

    var isSignedIn: Bool { currentUser != nil && !idToken.isEmpty }

    private var idToken: String = ""
    private var refreshToken: String = ""
    private var oauthListener: NWListener?
    private var oauthConnections: [NWConnection] = []
    private var oauthBuffers: [ObjectIdentifier: Data] = [:]
    private var oauthStateNonce: String?
    private var oauthTimeoutTask: Task<Void, Never>?
    private var idTokenExpiresAt: Date = .distantPast
    private var refreshTask: Task<Bool, Never>?
    private var isDeletingAccount = false

    private let keychainService = "com.linktomac.mac.auth"
    private let keychainAccount = "firebase_session"

    private var firebaseApiKey: String {
        if let v = Bundle.main.object(forInfoDictionaryKey: "FirebaseWebAPIKey") as? String, !v.isEmpty {
            return v
        }
        return ""
    }

    private var firebaseProjectId: String {
        if let v = Bundle.main.object(forInfoDictionaryKey: "FirebaseProjectID") as? String, !v.isEmpty {
            return v
        }
        return "linktomac"
    }

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.65"
    }

    private init() {
        restoreSessionFromKeychain()
    }

    // MARK: - Keychain Persistence

    private struct StoredSession: Codable {
        let user: AuthUserProfile
        let idToken: String
        let refreshToken: String
    }

    private func saveSession(_ session: StoredSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private func clearSessionStorage() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func restoreSessionFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let stored = try? JSONDecoder().decode(StoredSession.self, from: data) else {
            return
        }
        self.currentUser = stored.user
        self.idToken = stored.idToken
        self.refreshToken = stored.refreshToken
        self.idTokenExpiresAt = .distantPast
        Task {
            _ = await ensureFreshIdToken(forceRefresh: true)
            if self.isSignedIn {
                self.syncUserAndDevice(isNewLogin: false)
                await self.fetchAccountDevices()
                if !OnboardingStore.shared.mustShowOnboarding(isSignedIn: true) {
                    self.logEvent("app_open")
                }
            }
        }
    }

    // MARK: - Google Sign-In via Verified Loopback Firebase Web Auth

    func signInWithGoogle() {
        errorMessage = ""
        guard !firebaseApiKey.isEmpty else {
            errorMessage = "Firebase config missing from app bundle. Rebuild using build_mac_app.sh."
            return
        }
        stopOAuthListener()
        isBusy = true
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        oauthStateNonce = nonce

        do {
            // Bind strictly to IPv4 loopback (127.0.0.1) so LAN hosts cannot hit the OAuth callback.
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in
                    self?.handleOAuthConnection(conn)
                }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.oauthListener === listener else { return }
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue,
                           let url = URL(string: "http://127.0.0.1:\(port)/login?state=\(nonce)") {
                            NSWorkspace.shared.open(url)
                        }
                    case .failed(let err):
                        self.errorMessage = "Couldn't open local sign-in listener: \(err.localizedDescription)"
                        self.isBusy = false
                        self.stopOAuthListener()
                    default:
                        break
                    }
                }
            }
            listener.start(queue: .main)
            oauthListener = listener

            oauthTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                await MainActor.run {
                    guard let self, self.isBusy else { return }
                    self.errorMessage = "Sign-in timed out. Please try again."
                    self.isBusy = false
                    self.stopOAuthListener()
                }
            }
        } catch {
            errorMessage = "Couldn't start sign-in: \(error.localizedDescription)"
            isBusy = false
        }
    }

    func cancelGoogleSignIn() {
        stopOAuthListener()
        isBusy = false
    }

    private func stopOAuthListener() {
        oauthTimeoutTask?.cancel()
        oauthTimeoutTask = nil
        let oldConns = oauthConnections
        oauthConnections.removeAll()
        oauthBuffers.removeAll()
        oldConns.forEach { $0.cancel() }
        oauthListener?.cancel()
        oauthListener = nil
        oauthStateNonce = nil
    }

    private func handleOAuthConnection(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        oauthConnections.append(conn)
        oauthBuffers[key] = Data()
        conn.start(queue: .main)
        readOAuthChunk(conn, key: key)
    }

    private func readOAuthChunk(_ conn: NWConnection, key: ObjectIdentifier) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else {
                    conn.cancel()
                    return
                }
                guard self.oauthBuffers[key] != nil else {
                    conn.cancel()
                    return
                }
                if let data, !data.isEmpty {
                    self.oauthBuffers[key, default: Data()].append(data)
                }
                let accumulated = self.oauthBuffers[key] ?? Data()
                if accumulated.count > 131_072 {
                    self.oauthBuffers.removeValue(forKey: key)
                    self.sendHTTP(conn, status: "413 Payload Too Large", contentType: "text/plain", body: "Too large")
                    return
                }
                let sep = Data("\r\n\r\n".utf8)
                if let headerEnd = accumulated.range(of: sep) {
                    let headerData = accumulated[..<headerEnd.lowerBound]
                    let bodyData = accumulated[headerEnd.upperBound...]
                    let headerStr = String(decoding: headerData, as: UTF8.self)
                    let contentLength = headerStr
                        .components(separatedBy: "\r\n")
                        .first { $0.lowercased().hasPrefix("content-length:") }
                        .flatMap { Int($0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "") } ?? 0
                    if bodyData.count >= contentLength || isComplete || error != nil {
                        self.oauthBuffers.removeValue(forKey: key)
                        await self.dispatchOAuthRequest(conn: conn, headerStr: headerStr, bodyData: Data(bodyData.prefix(max(contentLength, bodyData.count))))
                        return
                    }
                } else if isComplete || error != nil {
                    self.oauthBuffers.removeValue(forKey: key)
                    conn.cancel()
                    return
                }
                self.readOAuthChunk(conn, key: key)
            }
        }
    }

    private func dispatchOAuthRequest(conn: NWConnection, headerStr: String, bodyData: Data) async {
        let lines = headerStr.components(separatedBy: "\r\n")
        let firstLine = lines.first ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let rawPath = parts.dropFirst().first.map(String.init) ?? "/"
        let hostHeader = lines
            .first { $0.lowercased().hasPrefix("host:") }
            .map { $0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces).lowercased() ?? "" } ?? ""
        guard hostHeader.hasPrefix("127.0.0.1:") || hostHeader.hasPrefix("localhost:") else {
            self.sendHTTP(conn, status: "403 Forbidden", contentType: "text/plain", body: "Forbidden")
            return
        }
        let comps = URLComponents(string: "http://127.0.0.1\(rawPath)")
        let path = comps?.path ?? rawPath

        if method == "GET" && path == "/login" {
            let queryState = comps?.queryItems?.first(where: { $0.name == "state" })?.value
            guard let expected = self.oauthStateNonce, !expected.isEmpty, queryState == expected else {
                self.sendHTTP(conn, status: "403 Forbidden", contentType: "text/plain", body: "Invalid state")
                return
            }
            let html = self.googlePopupHTML(state: expected)
            self.sendHTTP(conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: html)
        } else if method == "POST" && path == "/callback" {
            guard let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
                  let state = json["state"] as? String,
                  let expected = self.oauthStateNonce, !expected.isEmpty,
                  state == expected,
                  let token = json["idToken"] as? String,
                  !token.isEmpty else {
                self.sendHTTP(conn, status: "400 Bad Request", contentType: "application/json", body: #"{"ok":false}"#)
                return
            }
            let refresh = (json["refreshToken"] as? String) ?? ""
            self.sendHTTP(conn, status: "200 OK", contentType: "application/json", body: #"{"ok":true}"#)
            self.stopOAuthListener()
            await self.verifyAndCompleteSignIn(idToken: token, refreshToken: refresh)
        } else {
            self.sendHTTP(conn, status: "404 Not Found", contentType: "text/plain", body: "Not found")
        }
    }

    private func sendHTTP(_ conn: NWConnection, status: String, contentType: String, body: String) {
        let bodyData = Data(body.utf8)
        let headers = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(headers.utf8)
        payload.append(bodyData)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func googlePopupHTML(state: String) -> String {
        let apiKey = firebaseApiKey
        let projectId = firebaseProjectId
        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8" />
          <title>Sign in to LinkToMac</title>
          <style>
            * { box-sizing: border-box; }
            body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif; display:flex; align-items:center; justify-content:center; height:100vh; margin:0; background:#0f1115; color:#f5f5f7; }
            .card { background:#181b22; border:1px solid #2b303b; padding:36px 32px; border-radius:18px; box-shadow:0 16px 48px rgba(0,0,0,.45); max-width:390px; width:90%; text-align:center; }
            .badge { width:48px; height:48px; border-radius:50%; background:#175cd3; color:#fff; display:inline-flex; align-items:center; justify-content:center; font-size:22px; margin-bottom:14px; }
            .badge.ok { background:#067647; }
            h2 { margin:0 0 8px; font-size:22px; font-weight:600; }
            p { margin:0 0 20px; font-size:14px; line-height:1.5; color:#a8b0be; }
            button { background:#fff; color:#1f1f1f; border:1px solid #747775; border-radius:999px; padding:10px 20px; font-size:14px; font-weight:500; cursor:pointer; display:inline-flex; align-items:center; gap:10px; }
            button:hover { background:#f2f2f2; }
            #msg { margin-top:14px; font-size:13px; color:#a8b0be; }
          </style>
          <script src="https://www.gstatic.com/firebasejs/10.12.2/firebase-app-compat.js"></script>
          <script src="https://www.gstatic.com/firebasejs/10.12.2/firebase-auth-compat.js"></script>
        </head>
        <body>
          <div class="card">
            <div class="badge" id="badge">
              <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="white" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/></svg>
            </div>
            <h2 id="title">Sign in to LinkToMac</h2>
            <p id="sub">Use the same Google account on your Mac and Android phone so only your devices can pair.</p>
            <button id="btn">
              <svg width="18" height="18" viewBox="0 0 48 48"><path fill="#EA4335" d="M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z"/><path fill="#4285F4" d="M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z"/><path fill="#FBBC05" d="M10.53 28.59c-.48-1.45-.76-2.99-.76-4.59s.27-3.14.76-4.59l-7.98-6.19C.92 16.46 0 20.12 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z"/><path fill="#34A853" d="M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z"/></svg>
              Sign in with Google
            </button>
            <div id="msg"></div>
          </div>
          <script>
            firebase.initializeApp({
              apiKey: "\(apiKey)",
              authDomain: "\(projectId).firebaseapp.com",
              projectId: "\(projectId)"
            });
            async function run() {
              const msg = document.getElementById('msg');
              try {
                const res = await firebase.auth().signInWithPopup(new firebase.auth.GoogleAuthProvider());
                const idToken = await res.user.getIdToken(true);
                const refreshToken = res.user.refreshToken || "";
                const resp = await fetch('/callback', {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify({ state: "\(state)", idToken, refreshToken })
                });
                if (resp.ok) {
                  document.getElementById('badge').className = 'badge ok';
                  document.getElementById('badge').textContent = '✓';
                  document.getElementById('title').textContent = 'You’re signed in';
                  document.getElementById('sub').textContent = 'Returning to LinkToMac. You can close this tab if it stays open.';
                  document.getElementById('btn').style.display = 'none';
                  setTimeout(() => { try { window.close(); } catch (_) {} }, 600);
                } else {
                  msg.textContent = "Verification failed. Please return to LinkToMac and retry.";
                }
              } catch (e) {
                msg.textContent = e && e.message ? e.message : "Sign-in cancelled or popup blocked.";
              }
            }
            document.getElementById('btn').addEventListener('click', run);
          </script>
        </body>
        </html>
        """
    }

    // MARK: - Email/Password Fallback (Useful for Reviewers & Blocked Popups)

    func signInWithEmail(email: String, password: String, createAccount: Bool) async {
        errorMessage = ""
        guard !firebaseApiKey.isEmpty else {
            errorMessage = "Firebase config missing from app bundle."
            return
        }
        isBusy = true
        defer { isBusy = false }
        let endpoint = createAccount ? "accounts:signUp" : "accounts:signInWithPassword"
        guard let url = URL(string: "https://identitytoolkit.googleapis.com/v1/\(endpoint)?key=\(firebaseApiKey)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password,
            "returnSecureToken": true,
        ])
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            if let errObj = json["error"] as? [String: Any], let msg = errObj["message"] as? String {
                errorMessage = humanAuthError(msg)
                return
            }
            guard let idTok = json["idToken"] as? String,
                  let refTok = json["refreshToken"] as? String else {
                errorMessage = "Sign-in failed. Please check your credentials."
                return
            }
            await verifyAndCompleteSignIn(idToken: idTok, refreshToken: refTok)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verifyAndCompleteSignIn(idToken: String, refreshToken: String) async {
        guard let url = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=\(firebaseApiKey)") else {
            isBusy = false
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["idToken": idToken])
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            guard let users = json["users"] as? [[String: Any]],
                  let first = users.first,
                  let uid = first["localId"] as? String, !uid.isEmpty else {
                errorMessage = "Couldn't verify your sign-in token with Firebase."
                isBusy = false
                return
            }
            let profile = AuthUserProfile(
                uid: uid,
                email: first["email"] as? String,
                displayName: first["displayName"] as? String,
                photoUrl: first["photoUrl"] as? String
            )
            self.currentUser = profile
            self.idToken = idToken
            self.refreshToken = refreshToken
            self.saveSession(StoredSession(user: profile, idToken: idToken, refreshToken: refreshToken))
            self.errorMessage = ""
            self.isBusy = false
            ConnectionManager.shared.clearDeclineCooldowns()
            self.syncUserAndDevice(isNewLogin: true)
            self.logEvent("login")
            await self.fetchAccountDevices()
            if OnboardingStore.shared.step == .welcome || OnboardingStore.shared.step == .account {
                OnboardingStore.shared.setStep(.deviceName)
            }
            // Bring LinkToMac immediately back to the front after browser login completes.
            DashboardNavigation.shared.bringMainWindowToFront()
        } catch {
            errorMessage = "Network error verifying account: \(error.localizedDescription)"
            isBusy = false
        }
    }

    private func ensureFreshIdToken(forceRefresh: Bool = false) async -> Bool {
        if !forceRefresh, !idToken.isEmpty, idTokenExpiresAt > Date().addingTimeInterval(60) {
            return true
        }
        if let existing = refreshTask {
            return await existing.value
        }
        let task = Task<Bool, Never> { @MainActor in
            defer { self.refreshTask = nil }
            return await self.performTokenRefresh()
        }
        refreshTask = task
        return await task.value
    }

    private func performTokenRefresh() async -> Bool {
        guard !firebaseApiKey.isEmpty, !refreshToken.isEmpty, let user = currentUser else { return false }
        let expectedUid = user.uid
        guard let url = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(firebaseApiKey)") else { return false }
        var formAllowed = CharacterSet.alphanumerics
        formAllowed.insert(charactersIn: "-._~")
        let encodedRefresh = refreshToken.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? refreshToken
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "grant_type=refresh_token&refresh_token=\(encodedRefresh)".data(using: .utf8)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return false
        }
        // Abort if sign-out / account-switch happened while refresh was in flight.
        guard self.currentUser?.uid == expectedUid else { return false }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if http.statusCode != 200 {
            let errMsg = ((json["error"] as? [String: Any])?["message"] as? String ?? "").uppercased()
            if errMsg.contains("TOKEN_EXPIRED") || errMsg.contains("INVALID_REFRESH_TOKEN") || errMsg.contains("USER_DISABLED") || errMsg.contains("USER_NOT_FOUND") {
                self.signOut()
            }
            return false
        }
        guard let newId = json["id_token"] as? String, !newId.isEmpty else { return false }
        let newRefresh = (json["refresh_token"] as? String) ?? refreshToken
        let expiresIn = Double((json["expires_in"] as? String) ?? "3600") ?? 3600
        self.idToken = newId
        self.refreshToken = newRefresh
        self.idTokenExpiresAt = Date().addingTimeInterval(expiresIn)
        self.saveSession(StoredSession(user: user, idToken: newId, refreshToken: newRefresh))
        return true
    }

    // MARK: - Sign Out & Account Deletion

    func signOut() {
        let oldUid = currentUser?.uid
        let oldToken = idToken
        stopOAuthListener()
        // Snapshot token before clearing so deactivation/logout actually authenticates.
        if let uid = oldUid, !oldToken.isEmpty {
            let nowIso = ISO8601DateFormatter().string(from: Date())
            let base = "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents"
            let relayFields: [String: Any] = [
                "active": ["booleanValue": false],
                "controlHost": ["stringValue": ""],
                "videoHost": ["stringValue": ""],
                "token": ["stringValue": ""],
                "updatedAt": ["timestampValue": nowIso],
            ]
            let masks = relayFields.keys.map { "updateMask.fieldPaths=\($0)" }.joined(separator: "&")
            let statFields: [String: Any] = [
                "uid": ["stringValue": uid],
                "deviceId": ["stringValue": OnboardingStore.shared.deviceId],
                "platform": ["stringValue": "macos"],
                "appVersion": ["stringValue": appVersion],
                "event": ["stringValue": "logout"],
                "createdAt": ["timestampValue": nowIso],
            ]
            Task {
                await patchFirestore(urlString: "\(base)/users/\(uid)/sessions/current?\(masks)", fields: relayFields, tokenOverride: oldToken)
                _ = await postFirestore(urlString: "\(base)/users/\(uid)/stats", fields: statFields, tokenOverride: oldToken)
            }
        }
        currentUser = nil
        accountDevices = []
        idToken = ""
        refreshToken = ""
        idTokenExpiresAt = .distantPast
        errorMessage = ""
        ConnectionManager.shared.stopServer()
        ConnectionManager.shared.rotatePairingToken()
        ClipboardSyncManager.shared.clearHistory()
        AndroidAppsStore.shared.reset()
        clearSessionStorage()
        OnboardingStore.shared.resetForSignOut()
    }

    func deleteAccount() async -> String? {
        guard currentUser != nil, !idToken.isEmpty, !firebaseApiKey.isEmpty else {
            return "No signed-in account."
        }
        _ = await ensureFreshIdToken(forceRefresh: true)
        guard let activeUser = currentUser, !idToken.isEmpty else {
            return "No signed-in account."
        }
        // Check lastLoginAt via accounts:lookup before wiping Firestore so we don't destroy data on CREDENTIAL_TOO_OLD_LOGIN_AGAIN.
        if let lookupUrl = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=\(firebaseApiKey)") {
            var lookupReq = URLRequest(url: lookupUrl)
            lookupReq.httpMethod = "POST"
            lookupReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            lookupReq.httpBody = try? JSONSerialization.data(withJSONObject: ["idToken": idToken])
            if let (data, resp) = try? await URLSession.shared.data(for: lookupReq),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let users = json["users"] as? [[String: Any]],
               let lastLoginStr = users.first?["lastLoginAt"] as? String,
               let lastLoginMs = Double(lastLoginStr) {
                let ageSec = Date().timeIntervalSince1970 - (lastLoginMs / 1000.0)
                if ageSec > 240 {
                    return "Please sign out and sign back in, then try deleting again."
                }
            }
        }
        isDeletingAccount = true
        defer { isDeletingAccount = false }
        let base = "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents"
        // Delete subcollections (devices, stats, sessions) and user profile before Auth deletion.
        for sub in ["devices", "sessions", "stats"] {
            await deleteFirestoreCollection(urlString: "\(base)/users/\(activeUser.uid)/\(sub)")
        }
        if let url = URL(string: "\(base)/users/\(activeUser.uid)") {
            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            req.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: req)
        }
        guard let delUrl = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:delete?key=\(firebaseApiKey)") else {
            return "Invalid auth endpoint."
        }
        var req = URLRequest(url: delUrl)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["idToken": idToken])
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            if let errObj = json["error"] as? [String: Any], let msg = errObj["message"] as? String {
                return humanAuthError(msg)
            }
            // Clear session BEFORE stopServer() so Pinggy's onEndpointChanged doesn't re-create sessions/current.
            currentUser = nil
            accountDevices = []
            idToken = ""
            refreshToken = ""
            idTokenExpiresAt = .distantPast
            ConnectionManager.shared.stopServer()
            ConnectionManager.shared.rotatePairingToken()
            ClipboardSyncManager.shared.clearHistory()
            AndroidAppsStore.shared.reset()
            clearSessionStorage()
            OnboardingStore.shared.resetForSignOut()
            OnboardingStore.shared.step = .welcome
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func deleteFirestoreCollection(urlString: String) async {
        guard let url = URL(string: urlString) else { return }
        var listReq = URLRequest(url: url)
        listReq.httpMethod = "GET"
        listReq.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: listReq),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let docs = json["documents"] as? [[String: Any]] else {
            return
        }
        for doc in docs {
            guard let name = doc["name"] as? String,
                  let delUrl = URL(string: "https://firestore.googleapis.com/v1/\(name)") else { continue }
            var delReq = URLRequest(url: delUrl)
            delReq.httpMethod = "DELETE"
            delReq.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: delReq)
        }
    }

    // MARK: - Firestore REST Sync (Zero External SDK)

    func syncUserAndDevice(isNewLogin: Bool) {
        guard let user = currentUser, !idToken.isEmpty else { return }
        let store = OnboardingStore.shared
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let base = "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents"

        var userFields: [String: Any] = [
            "uid": ["stringValue": user.uid],
            "status": ["stringValue": "active"],
            "preferredLanguage": ["stringValue": LocalizationManager.shared.language.rawValue],
            "onboardingCompleted": ["booleanValue": store.completed],
            "onboardingStep": ["stringValue": store.completed ? "completed" : store.step.rawValue],
            "onboardingVersion": ["integerValue": String(OnboardingStep.currentVersion)],
            "lastPlatform": ["stringValue": "macos"],
            "appVersion": ["stringValue": appVersion],
        ]
        if let email = user.email { userFields["email"] = ["stringValue": email.lowercased()] }
        if let name = user.displayName { userFields["displayName"] = ["stringValue": name] }
        if let photo = user.photoUrl { userFields["photoUrl"] = ["stringValue": photo] }
        if isNewLogin { userFields["lastLoginAt"] = ["timestampValue": nowIso] }
        if store.completed { userFields["onboardingCompletedAt"] = ["timestampValue": nowIso] }

        let userMasks = userFields.keys.map { "updateMask.fieldPaths=\($0)" }.joined(separator: "&")
        Task {
            await patchFirestore(urlString: "\(base)/users/\(user.uid)?\(userMasks)", fields: userFields)
            let deviceFields: [String: Any] = [
                "deviceId": ["stringValue": store.deviceId],
                "platform": ["stringValue": "macos"],
                "displayName": ["stringValue": store.effectiveMacName],
                "model": ["stringValue": ProcessInfo.processInfo.hostName],
                "osVersion": ["stringValue": ProcessInfo.processInfo.operatingSystemVersionString],
                "appVersion": ["stringValue": appVersion],
                "flavor": ["stringValue": "macos"],
                "onboardingCompleted": ["booleanValue": store.completed],
                "onboardingStep": ["stringValue": store.completed ? "completed" : store.step.rawValue],
                "lastSeenAt": ["timestampValue": nowIso],
            ]
            let devMasks = deviceFields.keys.map { "updateMask.fieldPaths=\($0)" }.joined(separator: "&")
            await patchFirestore(
                urlString: "\(base)/users/\(user.uid)/devices/\(store.deviceId)?\(devMasks)",
                fields: deviceFields
            )
        }
    }

    func fetchAccountDevices() async {
        guard let user = currentUser, !idToken.isEmpty else { return }
        _ = await ensureFreshIdToken(forceRefresh: false)
        guard !idToken.isEmpty else { return }
        let urlString = "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents/users/\(user.uid)/devices"
        guard let url = URL(string: urlString) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        var result = try? await URLSession.shared.data(for: req)
        if let http = result?.1 as? HTTPURLResponse, http.statusCode == 401, await ensureFreshIdToken(forceRefresh: true) {
            req.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
            result = try? await URLSession.shared.data(for: req)
        }
        guard let (data, resp) = result,
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let docs = json["documents"] as? [[String: Any]] else {
            return
        }
        let myDeviceId = OnboardingStore.shared.deviceId
        var parsed: [AccountDeviceSummary] = []
        for doc in docs {
            guard let fields = doc["fields"] as? [String: Any] else { continue }
            func str(_ key: String) -> String {
                (fields[key] as? [String: Any])?["stringValue"] as? String ?? ""
            }
            let id = str("deviceId")
            if id.isEmpty || id == myDeviceId { continue }
            let lastSeen = (fields["lastSeenAt"] as? [String: Any])?["timestampValue"] as? String ?? ""
            parsed.append(AccountDeviceSummary(
                id: id,
                displayName: str("displayName").isEmpty ? str("model") : str("displayName"),
                platform: str("platform"),
                model: str("model"),
                appVersion: str("appVersion"),
                lastSeenAt: lastSeen
            ))
        }
        self.accountDevices = parsed.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }

    func publishRelaySession(active: Bool, host: String?, port: Int?, token: String) {
        guard !isDeletingAccount, let user = currentUser, !idToken.isEmpty else { return }
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let base = "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents"
        let relayHost = host ?? ""
        let relayPort = port ?? 54921
        let fields: [String: Any] = [
            "active": ["booleanValue": active],
            "mode": ["stringValue": "remote"],
            "sessionId": ["stringValue": "mac-\(OnboardingStore.shared.deviceId.prefix(8))"],
            "controlHost": ["stringValue": relayHost],
            "controlPort": ["integerValue": String(relayPort)],
            "videoHost": ["stringValue": relayHost],
            "videoPort": ["integerValue": String(relayPort)],
            "token": ["stringValue": token],
            "updatedAt": ["timestampValue": nowIso],
        ]
        let masks = fields.keys.map { "updateMask.fieldPaths=\($0)" }.joined(separator: "&")
        Task {
            await patchFirestore(urlString: "\(base)/users/\(user.uid)/sessions/current?\(masks)", fields: fields)
        }
    }

    func logEvent(_ event: String) {
        guard let user = currentUser, !idToken.isEmpty else { return }
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let url = "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents/users/\(user.uid)/stats"
        let fields: [String: Any] = [
            "uid": ["stringValue": user.uid],
            "deviceId": ["stringValue": OnboardingStore.shared.deviceId],
            "platform": ["stringValue": "macos"],
            "appVersion": ["stringValue": appVersion],
            "event": ["stringValue": String(event.prefix(64))],
            "createdAt": ["timestampValue": nowIso],
        ]
        Task { await postFirestore(urlString: url, fields: fields) }
    }

    func submitFeedback(rating: Int, category: String, message: String) async -> String? {
        guard let user = currentUser, !idToken.isEmpty else { return "Please sign in first." }
        guard (1...5).contains(rating) else { return "Choose a rating from 1 to 5." }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 2000 else { return "Feedback must be 2,000 bytes or fewer." }
        let nowIso = ISO8601DateFormatter().string(from: Date())
        let url = "https://firestore.googleapis.com/v1/projects/\(firebaseProjectId)/databases/(default)/documents/feedback"
        var fields: [String: Any] = [
            "uid": ["stringValue": user.uid],
            "platform": ["stringValue": "macos"],
            "appVersion": ["stringValue": appVersion],
            "deviceModel": ["stringValue": Host.current().localizedName ?? "Mac"],
            "rating": ["integerValue": String(rating)],
            "category": ["stringValue": category],
            "message": ["stringValue": trimmed],
            "createdAt": ["timestampValue": nowIso],
        ]
        if let email = user.email { fields["email"] = ["stringValue": email] }
        if let name = user.displayName { fields["displayName"] = ["stringValue": name] }
        let ok = await postFirestore(urlString: url, fields: fields)
        return ok ? nil : "Couldn't send feedback right now."
    }

    private func patchFirestore(urlString: String, fields: [String: Any], tokenOverride: String? = nil) async {
        guard let url = URL(string: urlString) else { return }
        if tokenOverride == nil {
            _ = await ensureFreshIdToken(forceRefresh: false)
        }
        let bearer = tokenOverride ?? idToken
        guard !bearer.isEmpty else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["fields": fields])
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return }
        if http.statusCode == 401 && tokenOverride == nil {
            let refreshed = await ensureFreshIdToken(forceRefresh: true)
            if refreshed {
                req.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
                _ = try? await URLSession.shared.data(for: req)
            }
        }
    }

    @discardableResult
    private func postFirestore(urlString: String, fields: [String: Any], tokenOverride: String? = nil) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        if tokenOverride == nil {
            _ = await ensureFreshIdToken(forceRefresh: false)
        }
        let bearer = tokenOverride ?? idToken
        guard !bearer.isEmpty else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["fields": fields])
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return false }
        if http.statusCode == 401 && tokenOverride == nil {
            let refreshed = await ensureFreshIdToken(forceRefresh: true)
            if refreshed {
                req.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
                guard let (_, retryResp) = try? await URLSession.shared.data(for: req),
                      let retryHttp = retryResp as? HTTPURLResponse else { return false }
                return (200...299).contains(retryHttp.statusCode)
            }
        }
        return (200...299).contains(http.statusCode)
    }

    private func humanAuthError(_ code: String) -> String {
        switch code {
        case "INVALID_LOGIN_CREDENTIALS", "INVALID_PASSWORD", "EMAIL_NOT_FOUND":
            return "Incorrect email or password."
        case "EMAIL_EXISTS":
            return "An account with this email already exists. Try signing in instead."
        case "WEAK_PASSWORD":
            return "Use a password of at least 6 characters."
        case "CREDENTIAL_TOO_OLD_LOGIN_AGAIN":
            return "Please sign out and sign back in, then try deleting again."
        default:
            return code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
