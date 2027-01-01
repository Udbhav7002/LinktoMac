package com.linktomac.android

import android.Manifest
import android.content.Intent
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.google.android.gms.auth.api.signin.GoogleSignIn
import com.google.android.gms.auth.api.signin.GoogleSignInOptions
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : ComponentActivity() {

    private var requestScreenCapture: (() -> Unit)? = null
    private var screenCaptureInFlight = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        LanguageManager.applySavedLanguage(this)
        CloudSessionSync.get(this).initialize()
        try {
            startForegroundService(Intent(this, LinkConnectionService::class.java))
        } catch (e: Exception) {
            Log.w("MainActivity", "Deferred service start: ${e.message}")
        }
        cleanupStaleShareCache()
        handleIncomingShareIntent(intent)
        enableEdgeToEdge()
        setContent {
            LinkToMacMaterialTheme {
                LinkToMacApp()
            }
        }
        maybeRequestScreenCapture()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingShareIntent(intent)
        maybeRequestScreenCapture()
    }

    override fun onDestroy() {
        requestScreenCapture = null
        super.onDestroy()
    }

    private fun maybeRequestScreenCapture() {
        if (screenCaptureInFlight) return
        if (!lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED)) return
        val cloudPending = CloudSessionSync.get(this).shouldRequestScreenCapture()
        val localPending = ScreenCameraStreamer.pendingLocalProjectionRequest
        if (!cloudPending && !localPending) return
        screenCaptureInFlight = true
        if (localPending) ScreenCameraStreamer.pendingLocalProjectionRequest = false
        try {
            requestScreenCapture?.invoke()
        } catch (e: Exception) {
            screenCaptureInFlight = false
            Log.w("MainActivity", "Screen capture request failed: ${e.message}")
        }
    }

    private enum class AppTab { HOME, SETTINGS }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable
    private fun LinkToMacApp() {
        val context = LocalContext.current
        val prefs = getSharedPreferences("linktomac", MODE_PRIVATE)
        var selectedTab by remember { mutableStateOf(AppTab.HOME) }
        var connected by remember { mutableStateOf(LinkConnectionService.isConnectedState) }
        var statusText by remember { mutableStateOf(LinkConnectionService.statusMessage) }
        var macName by remember { mutableStateOf(LinkConnectionService.connectedMacName) }
        var transport by remember { mutableStateOf(LinkConnectionService.activeTransport) }
        var discoveredHost by remember { mutableStateOf(LinkConnectionService.discoveredMacHost) }
        var discoveredPort by remember { mutableIntStateOf(LinkConnectionService.discoveredMacPort) }
        var discoveredName by remember { mutableStateOf(LinkConnectionService.discoveredMacName) }
        var batteryPct by remember { mutableIntStateOf(-1) }
        var batteryCharging by remember { mutableStateOf(false) }
        var tokenInput by remember { mutableStateOf(prefs.getString("lastToken", "") ?: "") }
        var permissions by remember { mutableStateOf(SettingsIntents.permissionStates(context)) }
        var postNotificationsGranted by remember { mutableStateOf(SettingsIntents.hasPostNotificationsPermission(context)) }
        var allFilesGranted by remember { mutableStateOf(FilePhotosBridge.hasAllFilesAccess()) }
        val cloudSync = remember { CloudSessionSync.get(applicationContext) }
        var isSignedIn by remember { mutableStateOf(cloudSync.isSignedIn()) }
        var accountEmail by remember { mutableStateOf(cloudSync.currentUserEmail()) }
        var accountName by remember { mutableStateOf(cloudSync.currentDisplayName()) }
        var authBusy by remember { mutableStateOf(false) }
        var googleStatus by remember { mutableStateOf("") }
        val defaultModelName = remember { "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}" }
        var deviceName by remember {
            mutableStateOf(
                OnboardingStateMachine.sanitizeDeviceName(
                    prefs.getString("device_display_name", null),
                    defaultModelName,
                )
            )
        }
        var onboardingCompleted by remember { mutableStateOf(prefs.getBoolean("has_completed_onboarding", false)) }
        var onboardingVersion by remember { mutableIntStateOf(prefs.getInt("onboarding_version", 0)) }
        var onboardingStep by remember {
            mutableStateOf(OnboardingStep.fromId(prefs.getString("onboarding_step", OnboardingStep.WELCOME.id)))
        }
        var onboardingMode by remember { mutableStateOf(OnboardingMode.FIRST_LAUNCH) }
        var forceOnboarding by remember { mutableStateOf(false) }
        var showConnect by remember { mutableStateOf(false) }
        var showSetup by remember { mutableStateOf(false) }
        var showHelp by remember { mutableStateOf(false) }
        var showFeedback by remember { mutableStateOf(false) }
        var feedbackBusy by remember { mutableStateOf(false) }
        var feedbackError by remember { mutableStateOf("") }
        var showDeleteAccount by remember { mutableStateOf(false) }
        var deleteBusy by remember { mutableStateOf(false) }
        var deleteError by remember { mutableStateOf("") }
        var pollCount by remember { mutableIntStateOf(0) }
        var clipboardItems by remember { mutableStateOf<List<AndroidClipboardItem>>(emptyList()) }
        var actionFeedback by remember { mutableStateOf("") }
        val coroutineScope = rememberCoroutineScope()

        fun persistOnboarding(step: OnboardingStep, completed: Boolean = onboardingCompleted, version: Int = onboardingVersion) {
            onboardingStep = step
            onboardingCompleted = completed
            onboardingVersion = version
            prefs.edit()
                .putString("onboarding_step", step.id)
                .putBoolean("has_completed_onboarding", completed)
                .putInt("onboarding_version", version)
                .apply()
            cloudSync.syncCurrentState(isNewLogin = false)
        }

        val deviceNameSyncJob = remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
        fun saveDeviceName(raw: String) {
            val sanitized = OnboardingStateMachine.sanitizeDeviceName(raw, defaultModelName)
            deviceName = raw
            prefs.edit().putString("device_display_name", sanitized).apply()
            deviceNameSyncJob.value?.cancel()
            deviceNameSyncJob.value = coroutineScope.launch {
                delay(800)
                cloudSync.syncCurrentState(isNewLogin = false)
            }
        }

        LaunchedEffect(isSignedIn, onboardingCompleted) {
            if (isSignedIn && onboardingCompleted) {
                cloudSync.logEvent("app_open", mapOf("flavor" to BuildConfig.FLAVOR_LABEL))
            }
        }

        fun connect(host: String, port: Int, token: String = tokenInput, name: String = "", mode: String = "") {
            tokenInput = token
            selectedTab = AppTab.HOME
            showConnect = false
            triggerConnect(host, port, token, name, mode)
        }

        val projectionLauncher = rememberLauncherForActivityResult(
            ActivityResultContracts.StartActivityForResult()
        ) { result ->
            screenCaptureInFlight = false
            if (result.resultCode == RESULT_OK && result.data != null) {
                try {
                    if (Build.VERSION.SDK_INT >= 34) {
                        val ok = LinkConnectionService.instance?.beginMediaProjectionForeground() ?: false
                        if (!ok) {
                            LinkConnectionService.statusMessage = StatusCatalog.S.SCREEN_APPROVAL_NEEDED
                            return@rememberLauncherForActivityResult
                        }
                    }
                    val manager = getSystemService(MEDIA_PROJECTION_SERVICE)
                        as android.media.projection.MediaProjectionManager
                    ScreenCameraStreamer.activeMediaProjection =
                        manager.getMediaProjection(result.resultCode, result.data!!)
                    if (CloudSessionSync.get(applicationContext).pendingRemoteVideo) {
                        CloudSessionSync.get(applicationContext).startRemoteVideo()
                    } else {
                        ScreenCameraStreamer.handleStreamControl(applicationContext, "MIRROR")
                    }
                } catch (e: Exception) {
                    Log.w("MainActivity", "Screen capture setup failed: ${e.message}")
                    LinkConnectionService.statusMessage = StatusCatalog.S.REMOTE_VIDEO_FAILED
                }
            } else {
                CloudSessionSync.get(applicationContext).pendingRemoteVideo = false
                ScreenCameraStreamer.pendingLocalProjectionRequest = false
            }
        }

        DisposableEffect(Unit) {
            requestScreenCapture = {
                val manager = getSystemService(MEDIA_PROJECTION_SERVICE)
                    as android.media.projection.MediaProjectionManager
                projectionLauncher.launch(manager.createScreenCaptureIntent())
            }
            onDispose { requestScreenCapture = null }
        }

        val qrLauncher = rememberLauncherForActivityResult(ScanContract()) { result ->
            val contents = result.contents ?: return@rememberLauncherForActivityResult
            try {
                val json = JSONObject(contents)
                val endpoint = EndpointParser.sanitize(
                    json.optString("host").trim(),
                    json.optInt("port", 54921),
                )
                if (!EndpointParser.isValidHost(endpoint.host)) {
                    LinkConnectionService.statusMessage = StatusCatalog.S.QR_UNRECOGNIZED
                } else {
                    connect(
                        host = endpoint.host,
                        port = endpoint.port,
                        token = json.optString("token"),
                        name = json.optString("macName"),
                        mode = json.optString("mode"),
                    )
                }
            } catch (e: Exception) {
                Log.w("MainActivity", "QR payload rejected: ${e.message}")
                LinkConnectionService.statusMessage = StatusCatalog.S.QR_UNRECOGNIZED
            }
        }

        val permissionLauncher = rememberLauncherForActivityResult(
            ActivityResultContracts.RequestMultiplePermissions()
        ) {
            permissions = SettingsIntents.permissionStates(context)
            postNotificationsGranted = SettingsIntents.hasPostNotificationsPermission(context)
        }

        val postNotifLauncher = rememberLauncherForActivityResult(
            ActivityResultContracts.RequestPermission()
        ) {
            postNotificationsGranted = SettingsIntents.hasPostNotificationsPermission(context)
        }

        val filePickerLauncher = rememberLauncherForActivityResult(
            ActivityResultContracts.OpenMultipleDocuments()
        ) { uris ->
            if (uris.isEmpty()) return@rememberLauncherForActivityResult
            val targetName = macName.ifBlank { "your Mac" }
            actionFeedback = if (uris.size == 1) {
                "Sending file to $targetName…"
            } else {
                "Sending ${uris.size} files to $targetName…"
            }
            uris.forEach { uri ->
                LinkConnectionService.runWhenAuthenticated {
                    FilePhotosBridge.streamUriToMac(applicationContext, uri)
                }
            }
        }

        val googleLauncher = rememberLauncherForActivityResult(
            ActivityResultContracts.StartActivityForResult()
        ) { result ->
            authBusy = false
            try {
                val account = GoogleSignIn.getSignedInAccountFromIntent(result.data)
                    .getResult(com.google.android.gms.common.api.ApiException::class.java)
                val idToken = account?.idToken
                if (idToken == null) {
                    googleStatus = "Sign-in returned no token. Please check your connection and try again."
                } else {
                    authBusy = true
                    cloudSync.signInWithGoogle(
                        idToken,
                        onSuccess = {
                            authBusy = false
                            googleStatus = ""
                            isSignedIn = cloudSync.isSignedIn()
                            accountEmail = cloudSync.currentUserEmail()
                            accountName = cloudSync.currentDisplayName()
                            if (onboardingStep == OnboardingStep.WELCOME || onboardingStep == OnboardingStep.ACCOUNT) {
                                persistOnboarding(OnboardingStep.DEVICE_NAME, completed = onboardingCompleted, version = onboardingVersion)
                            }
                        },
                        onError = {
                            authBusy = false
                            googleStatus = it
                        },
                    )
                }
            } catch (e: com.google.android.gms.common.api.ApiException) {
                Log.w("MainActivity", "Google sign-in ApiException code=${e.statusCode}: ${e.message}", e)
                googleStatus = when (e.statusCode) {
                    10 -> "Sign-in isn't available for this app build yet. Please check your app configuration and try again."
                    7 -> "No internet connection. Connect to Wi-Fi or mobile data and try again."
                    12501 -> "Sign-in was cancelled."
                    12500 -> "Google Play Services sign-in configuration error (12500)."
                    else -> "Google sign-in failed (code ${e.statusCode}). Please try again."
                }
            } catch (e: Exception) {
                Log.w("MainActivity", "Google sign-in failed: ${e.message}", e)
                googleStatus = "Sign-in failed: ${e.localizedMessage ?: "Please try again."}"
            }
        }

        fun launchGoogleSignIn() {
            googleStatus = ""
            authBusy = true
            try {
                val options = GoogleSignInOptions.Builder(GoogleSignInOptions.DEFAULT_SIGN_IN)
                    .requestIdToken(getString(R.string.default_web_client_id))
                    .requestEmail()
                    .build()
                googleLauncher.launch(GoogleSignIn.getClient(this@MainActivity, options).signInIntent)
            } catch (e: Exception) {
                authBusy = false
                Log.w("MainActivity", "Google sign-in launch failed: ${e.message}")
                googleStatus = "Google services are unavailable on this device."
            }
        }

        fun signOutAndReset() {
            cloudSync.signOut()
            try {
                val options = GoogleSignInOptions.Builder(GoogleSignInOptions.DEFAULT_SIGN_IN)
                    .requestIdToken(getString(R.string.default_web_client_id))
                    .requestEmail()
                    .build()
                GoogleSignIn.getClient(applicationContext, options).signOut()
            } catch (_: Exception) {}
            isSignedIn = false
            accountEmail = null
            accountName = null
            googleStatus = ""
            onboardingMode = OnboardingMode.FIRST_LAUNCH
            persistOnboarding(OnboardingStep.ACCOUNT, completed = false, version = OnboardingStep.CURRENT_VERSION)
        }

        LaunchedEffect(Unit) {
            while (true) {
                connected = LinkConnectionService.isConnectedState
                statusText = LinkConnectionService.statusMessage
                macName = LinkConnectionService.connectedMacName
                transport = LinkConnectionService.activeTransport
                discoveredHost = LinkConnectionService.discoveredMacHost
                discoveredPort = LinkConnectionService.discoveredMacPort
                discoveredName = LinkConnectionService.discoveredMacName
                if (pollCount % 5 == 0 || showSetup) {
                    permissions = SettingsIntents.permissionStates(context)
                    postNotificationsGranted = SettingsIntents.hasPostNotificationsPermission(context)
                    allFilesGranted = FilePhotosBridge.hasAllFilesAccess()
                    val manager = getSystemService(BATTERY_SERVICE) as BatteryManager
                    val capacity = manager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
                    batteryPct = if (capacity in 1..100) capacity else -1
                    batteryCharging = manager.isCharging
                    isSignedIn = cloudSync.isSignedIn()
                    accountEmail = cloudSync.currentUserEmail()
                    accountName = cloudSync.currentDisplayName()
                }
                if (connected && pollCount % 2 == 0) {
                    clipboardItems = withContext(Dispatchers.IO) {
                        ClipboardHistoryStore.getItems(applicationContext)
                    }
                }
                if (!screenCaptureInFlight &&
                    lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED) &&
                    (cloudSync.shouldRequestScreenCapture() || ScreenCameraStreamer.pendingLocalProjectionRequest)
                ) {
                    screenCaptureInFlight = true
                    ScreenCameraStreamer.pendingLocalProjectionRequest = false
                    try {
                        requestScreenCapture?.invoke()
                    } catch (e: Exception) {
                        screenCaptureInFlight = false
                        Log.w("MainActivity", "Screen capture launch failed: ${e.message}")
                    }
                }
                pollCount++
                delay(1_000)
            }
        }

        val flavorPermissionOrder = remember { OnboardingStateMachine.permissionOrderForFlavor(BuildConfig.IS_FULL_FLAVOR) }
        val pendingCount = flavorPermissionOrder.count { permissions[it] != true }
        val busy = statusText.startsWith("Connecting") ||
            statusText.startsWith("Reconnecting") ||
            statusText.startsWith("Waiting") ||
            statusText.startsWith("Cable detected")

        val onboardingSnapshot = OnboardingSnapshot(
            version = onboardingVersion,
            completed = onboardingCompleted,
            step = onboardingStep,
            loginStatus = if (isSignedIn) LoginStatus.SIGNED_IN else LoginStatus.SIGNED_OUT,
            deviceDisplayName = deviceName,
        )
        val mustShowOnboarding = forceOnboarding ||
            OnboardingStateMachine.mustShowOnboarding(onboardingSnapshot, isSignedIn)

        if (mustShowOnboarding) {
            val activeStep = if (!isSignedIn && onboardingStep != OnboardingStep.WELCOME && onboardingStep != OnboardingStep.ACCOUNT) {
                OnboardingStep.ACCOUNT
            } else {
                onboardingStep
            }
            OnboardingHost(
                currentStep = activeStep,
                mode = onboardingMode,
                isSignedIn = isSignedIn,
                accountEmail = accountEmail,
                accountName = accountName,
                authBusy = authBusy,
                authError = googleStatus,
                deviceName = deviceName,
                permissions = permissions,
                postNotificationsGranted = postNotificationsGranted,
                allFilesGranted = allFilesGranted,
                connected = connected,
                connectedMacName = macName.ifBlank { "your Mac" },
                discoveredHost = discoveredHost,
                discoveredPort = discoveredPort,
                discoveredName = discoveredName,
                onStepChange = { next ->
                    if (next == OnboardingStep.DEVICE_NAME && !isSignedIn) {
                        persistOnboarding(OnboardingStep.ACCOUNT)
                    } else {
                        persistOnboarding(next)
                    }
                },
                onGoogleSignIn = { launchGoogleSignIn() },
                onDeviceNameChange = { saveDeviceName(it) },
                onRequestPostNotifications = {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        if (!postNotificationsGranted) {
                            postNotifLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                        } else {
                            try { startActivity(SettingsIntents.appInfoIntent(context)) } catch (_: Exception) {}
                        }
                    }
                },
                onRequestPermission = { key ->
                    val runtimePermissions = runtimePermissionsFor(key)
                    if (permissions[key] != true && runtimePermissions.isNotEmpty()) {
                        permissionLauncher.launch(runtimePermissions)
                    } else {
                        SettingsIntents.launchBest(context, key)
                    }
                },
                onAllFilesAccess = { FilePhotosBridge.openAllFilesAccessSettings(context) },
                onOpenAppInfo = {
                    try { startActivity(SettingsIntents.appInfoIntent(context)) } catch (_: Exception) {}
                },
                onScanQr = {
                    val options = ScanOptions().apply {
                        setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        setPrompt("Scan the QR code shown in LinkToMac on your Mac")
                        setBeepEnabled(false)
                        setOrientationLocked(false)
                        setCaptureActivity(ThemedScanActivity::class.java)
                    }
                    qrLauncher.launch(options)
                },
                onConnectDiscovered = { host, port, name ->
                    val savedName = prefs.getString("lastMacName", "") ?: ""
                    val sameMac = savedName.isNotBlank() &&
                        (name.equals(savedName, ignoreCase = true) || name.equals("LinkToMac-$savedName", ignoreCase = true))
                    connect(host, port, token = if (sameMac) tokenInput else "", name = name)
                },
                onConnectUsb = { connect("127.0.0.1", 54921) },
                onConnectManual = { address ->
                    val endpoint = EndpointParser.sanitize(address)
                    if (EndpointParser.isValidHost(endpoint.host)) {
                        connect(endpoint.host, endpoint.port, mode = EndpointParser.classifyMode(endpoint.host))
                        true
                    } else false
                },
                onRefreshPermissions = {
                    permissions = SettingsIntents.permissionStates(context)
                    postNotificationsGranted = SettingsIntents.hasPostNotificationsPermission(context)
                    allFilesGranted = FilePhotosBridge.hasAllFilesAccess()
                },
                onComplete = {
                    if (isSignedIn) {
                        forceOnboarding = false
                        onboardingMode = OnboardingMode.FIRST_LAUNCH
                        persistOnboarding(
                            OnboardingStep.COMPLETED,
                            completed = true,
                            version = OnboardingStep.CURRENT_VERSION,
                        )
                        prefs.edit().putBoolean("setup_wizard_done", true).apply()
                        cloudSync.logEvent("onboarding_complete", mapOf("flavor" to BuildConfig.FLAVOR_LABEL))
                    }
                },
                onCancelReopen = {
                    forceOnboarding = false
                    onboardingMode = OnboardingMode.FIRST_LAUNCH
                },
            )
            return
        }

        Scaffold(
            topBar = {
                CenterAlignedTopAppBar(
                    title = {
                        Text(
                            if (selectedTab == AppTab.HOME) "LinkToMac" else "Settings",
                            fontWeight = FontWeight.SemiBold,
                        )
                    },
                    colors = TopAppBarDefaults.centerAlignedTopAppBarColors(
                        containerColor = MaterialTheme.colorScheme.surface,
                    ),
                )
            },
            bottomBar = {
                NavigationBar {
                    NavigationBarItem(
                        selected = selectedTab == AppTab.HOME,
                        onClick = { selectedTab = AppTab.HOME },
                        icon = { Icon(painterResource(R.drawable.ic_home), contentDescription = null) },
                        label = { Text("Home") },
                    )
                    NavigationBarItem(
                        selected = selectedTab == AppTab.SETTINGS,
                        onClick = { selectedTab = AppTab.SETTINGS },
                        icon = { Icon(painterResource(R.drawable.ic_settings), contentDescription = null) },
                        label = { Text("Settings") },
                    )
                }
            },
        ) { contentPadding ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(contentPadding),
                contentAlignment = Alignment.TopCenter,
            ) {
                when (selectedTab) {
                    AppTab.HOME -> HomeScreen(
                        connected = connected,
                        busy = busy,
                        statusText = StatusCatalog.friendlyStatus(statusText),
                        macName = macName.ifBlank { "your Mac" },
                        transport = transport,
                        batteryPct = batteryPct,
                        batteryCharging = batteryCharging,
                        discoveredHost = discoveredHost,
                        discoveredName = discoveredName,
                        pendingCount = pendingCount,
                        clipboardItems = clipboardItems,
                        actionFeedback = actionFeedback,
                        onConnect = { showConnect = true },
                        onConnectDiscovered = {
                            val savedName = prefs.getString("lastMacName", "") ?: ""
                            val sameMac = savedName.isNotBlank() &&
                                (discoveredName.equals(savedName, ignoreCase = true) || discoveredName.equals("LinkToMac-$savedName", ignoreCase = true))
                            connect(discoveredHost, discoveredPort, token = if (sameMac) tokenInput else "", name = discoveredName)
                        },
                        onDisconnect = {
                            startService(Intent(this@MainActivity, LinkConnectionService::class.java).apply {
                                action = "DISCONNECT"
                            })
                        },
                        onDismissWarning = {
                            val healthy = StatusCatalog.connectedFor(transport)
                            LinkConnectionService.statusMessage = healthy
                            statusText = healthy
                        },
                        onSendFile = { filePickerLauncher.launch(arrayOf("*/*")) },
                        onPushClipboard = {
                            ClipboardManagerBridge.sendCurrentClipboardToMac(applicationContext)
                            actionFeedback = "Clipboard pushed to ${macName.ifBlank { "your Mac" }}"
                            coroutineScope.launch {
                                delay(300)
                                clipboardItems = withContext(Dispatchers.IO) {
                                    ClipboardHistoryStore.getItems(applicationContext)
                                }
                            }
                        },
                        onSaveClipboardImage = { item ->
                            coroutineScope.launch {
                                val saved = withContext(Dispatchers.IO) {
                                    val bytes = ClipboardHistoryStore.readImageBytes(item) ?: return@withContext false
                                    ClipboardHistoryStore.saveImageToGallery(
                                        applicationContext,
                                        bytes,
                                        item.content
                                    ) != null
                                }
                                actionFeedback = if (saved) {
                                    "Saved image to Pictures/LinkToMac"
                                } else {
                                    "Couldn't save image"
                                }
                            }
                        },
                        onSetup = { showSetup = true },
                        onHelp = { showHelp = true },
                    )
                    AppTab.SETTINGS -> SettingsScreen(
                        accountEmail = accountEmail,
                        deviceName = deviceName,
                        googleStatus = googleStatus,
                        onDeviceNameChange = { saveDeviceName(it) },
                        onAddressConnect = { address ->
                            val endpoint = EndpointParser.sanitize(address)
                            if (EndpointParser.isValidHost(endpoint.host)) {
                                connect(
                                    endpoint.host,
                                    endpoint.port,
                                    mode = EndpointParser.classifyMode(endpoint.host),
                                )
                                true
                            } else false
                        },
                        onGoogleSignIn = { launchGoogleSignIn() },
                        onGoogleSignOut = { signOutAndReset() },
                        onDeleteAccount = {
                            deleteError = ""
                            showDeleteAccount = true
                        },
                        onFeedback = {
                            feedbackError = ""
                            showFeedback = true
                        },
                        onRunOnboarding = {
                            onboardingMode = OnboardingMode.REOPEN
                            onboardingStep = OnboardingStep.WELCOME
                            forceOnboarding = true
                        },
                        onHelp = { showHelp = true },
                        onSetup = { showSetup = true },
                    )
                }
            }
        }

        if (showConnect) {
            ConnectSheet(
                discoveredName = discoveredName,
                discoveredAvailable = discoveredHost.isNotBlank(),
                onDismiss = { showConnect = false },
                onScan = {
                    showConnect = false
                    val options = ScanOptions().apply {
                        setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        setPrompt("Scan the QR code shown in LinkToMac on your Mac")
                        setBeepEnabled(false)
                        setOrientationLocked(false)
                        setCaptureActivity(ThemedScanActivity::class.java)
                    }
                    qrLauncher.launch(options)
                },
                onConnectDiscovered = {
                    val savedName = prefs.getString("lastMacName", "") ?: ""
                    val sameMac = savedName.isNotBlank() &&
                        (discoveredName.equals(savedName, ignoreCase = true) || discoveredName.equals("LinkToMac-$savedName", ignoreCase = true))
                    connect(discoveredHost, discoveredPort, token = if (sameMac) tokenInput else "", name = discoveredName)
                },
                onConnectUsb = { connect("127.0.0.1", 54921) },
                onManual = {
                    showConnect = false
                    selectedTab = AppTab.SETTINGS
                },
            )
        }

        if (showSetup) {
            SetupSheet(
                permissions = permissions,
                allFilesGranted = allFilesGranted,
                onDismiss = {
                    showSetup = false
                    prefs.edit().putBoolean("setup_wizard_done", true).apply()
                    permissions = SettingsIntents.permissionStates(context)
                    allFilesGranted = FilePhotosBridge.hasAllFilesAccess()
                },
                onPermission = { key ->
                    val runtimePermissions = runtimePermissionsFor(key)
                    if (permissions[key] != true && runtimePermissions.isNotEmpty()) {
                        permissionLauncher.launch(runtimePermissions)
                    } else {
                        // Granted rows open their real settings screen for review;
                        // denied runtime rows use the native permission prompt.
                        SettingsIntents.launchBest(context, key)
                    }
                },
                onAllFilesAccess = {
                    FilePhotosBridge.openAllFilesAccessSettings(context)
                },
                onAppInfo = {
                    try {
                        startActivity(SettingsIntents.appInfoIntent(context))
                    } catch (_: Exception) {}
                },
            )
        }

        if (showHelp) {
            ConnectionHelpSheet(
                targetHost = discoveredHost.ifBlank { prefs.getString("lastHost", "") ?: "" },
                onDismiss = { showHelp = false },
                onConnectUsb = {
                    showHelp = false
                    connect("127.0.0.1", 54921)
                },
                onDeveloperOptions = {
                    try {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS))
                    } catch (_: Exception) {
                        try { startActivity(Intent(Settings.ACTION_DEVICE_INFO_SETTINGS)) } catch (_: Exception) {}
                    }
                },
            )
        }

        if (showFeedback) {
            FeedbackDialog(
                busy = feedbackBusy,
                error = feedbackError,
                onDismiss = { if (!feedbackBusy) showFeedback = false },
                onSubmit = { rating, category, message ->
                    feedbackBusy = true
                    feedbackError = ""
                    cloudSync.submitFeedback(
                        rating = rating,
                        category = category,
                        message = message,
                        onSuccess = {
                            feedbackBusy = false
                            showFeedback = false
                            actionFeedback = "Thanks! Your feedback was sent."
                        },
                        onError = {
                            feedbackBusy = false
                            feedbackError = it
                        },
                    )
                },
            )
        }

        if (showDeleteAccount) {
            DeleteAccountDialog(
                busy = deleteBusy,
                error = deleteError,
                onDismiss = { if (!deleteBusy) showDeleteAccount = false },
                onConfirm = {
                    deleteBusy = true
                    deleteError = ""
                    cloudSync.deleteAccount(
                        onSuccess = {
                            deleteBusy = false
                            showDeleteAccount = false
                            isSignedIn = false
                            accountEmail = null
                            accountName = null
                            onboardingCompleted = false
                            onboardingStep = OnboardingStep.WELCOME
                            onboardingMode = OnboardingMode.FIRST_LAUNCH
                        },
                        onError = {
                            deleteBusy = false
                            deleteError = it
                        },
                    )
                },
            )
        }
    }

    @Composable
    private fun HomeScreen(
        connected: Boolean,
        busy: Boolean,
        statusText: String,
        macName: String,
        transport: String,
        batteryPct: Int,
        batteryCharging: Boolean,
        discoveredHost: String,
        discoveredName: String,
        pendingCount: Int,
        clipboardItems: List<AndroidClipboardItem>,
        actionFeedback: String,
        onConnect: () -> Unit,
        onConnectDiscovered: () -> Unit,
        onDisconnect: () -> Unit,
        onDismissWarning: () -> Unit,
        onSendFile: () -> Unit,
        onPushClipboard: () -> Unit,
        onSaveClipboardImage: (AndroidClipboardItem) -> Unit,
        onSetup: () -> Unit,
        onHelp: () -> Unit,
    ) {
        ScreenColumn {
            ConnectionCard(
                connected = connected,
                busy = busy,
                statusText = statusText,
                macName = macName,
                transport = transport,
                batteryPct = batteryPct,
                batteryCharging = batteryCharging,
                onConnect = onConnect,
                onDisconnect = onDisconnect,
                onDismissWarning = onDismissWarning,
                onHelp = onHelp,
            )
            if (connected) {
                QuickActionsCard(
                    clipboardItems = clipboardItems,
                    feedback = actionFeedback,
                    onSendFile = onSendFile,
                    onPushClipboard = onPushClipboard,
                    onSaveClipboardImage = onSaveClipboardImage,
                )
            }
            if (!connected && discoveredHost.isNotBlank()) {
                OutlinedCard(Modifier.fillMaxWidth()) {
                    ListItem(
                        headlineContent = { Text("Mac found nearby") },
                        supportingContent = {
                            Text(discoveredName.removePrefix("LinkToMac-").ifBlank { "Connect over this Wi-Fi network" })
                        },
                        leadingContent = {
                            Icon(painterResource(R.drawable.ic_wifi), contentDescription = null)
                        },
                        trailingContent = {
                            TextButton(onClick = onConnectDiscovered) { Text("Connect") }
                        },
                    )
                }
            }
            SetupCard(pendingCount = pendingCount, onSetup = onSetup)
            SectionTitle("Everything in one place")
            Card(Modifier.fillMaxWidth()) {
                FeatureRow(
                    iconRes = R.drawable.ic_bell,
                    title = "Notifications and messages",
                    description = "Read, reply, and manage conversations from your Mac.",
                )
                HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                FeatureRow(
                    iconRes = R.drawable.ic_accessibility,
                    title = "Screen and remote control",
                    description = "Mirror your screen, camera, and microphone securely.",
                )
                HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                FeatureRow(
                    iconRes = R.drawable.ic_folder,
                    title = "Files, photos, and clipboard",
                    description = "Move content between your phone and Mac without cables.",
                )
            }
            TextButton(onClick = onHelp, modifier = Modifier.fillMaxWidth()) {
                Text("Connection help and diagnostics")
            }
        }
    }

    @Composable
    private fun ConnectionCard(
        connected: Boolean,
        busy: Boolean,
        statusText: String,
        macName: String,
        transport: String,
        batteryPct: Int,
        batteryCharging: Boolean,
        onConnect: () -> Unit,
        onDisconnect: () -> Unit,
        onDismissWarning: () -> Unit,
        onHelp: () -> Unit,
    ) {
        ElevatedCard(
            modifier = Modifier.fillMaxWidth(),
            colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.surface),
        ) {
            Column(
                modifier = Modifier.padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Surface(
                        shape = CircleShape,
                        color = if (connected) MaterialTheme.colorScheme.tertiaryContainer
                        else MaterialTheme.colorScheme.primaryContainer,
                        modifier = Modifier.size(52.dp),
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(
                                painter = painterResource(
                                    when {
                                        connected && transport == "USB" -> R.drawable.ic_usb
                                        connected -> R.drawable.ic_wifi
                                        else -> R.drawable.ic_link
                                    }
                                ),
                                contentDescription = null,
                                tint = if (connected) MaterialTheme.colorScheme.onTertiaryContainer
                                else MaterialTheme.colorScheme.onPrimaryContainer,
                                modifier = Modifier.size(26.dp),
                            )
                        }
                    }
                    Column(Modifier.weight(1f)) {
                        Text(
                            if (connected) "Connected to $macName" else "Connect to your Mac",
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            if (connected) StatusCatalog.transportLabel(transport) else statusText,
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                        )
                    }
                }
                if (connected && isTransientWarningStatus(statusText)) {
                    Surface(
                        color = MaterialTheme.colorScheme.errorContainer,
                        shape = MaterialTheme.shapes.small,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier.padding(start = 12.dp, top = 6.dp, bottom = 6.dp, end = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                statusText,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onErrorContainer,
                                modifier = Modifier
                                    .weight(1f)
                                    .semantics { liveRegion = LiveRegionMode.Polite },
                            )
                            TextButton(
                                onClick = onDismissWarning,
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                            ) {
                                Text("Dismiss", color = MaterialTheme.colorScheme.onErrorContainer)
                            }
                        }
                    }
                }
                if (busy && !connected) {
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                }
                if (connected && batteryPct in 1..100) {
                    Text(
                        if (batteryCharging) "Phone battery $batteryPct% · Charging" else "Phone battery $batteryPct%",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (connected) {
                    OutlinedButton(onClick = onDisconnect, modifier = Modifier.fillMaxWidth()) {
                        Text("Disconnect")
                    }
                } else {
                    Button(onClick = onConnect, modifier = Modifier.fillMaxWidth()) {
                        Text(if (busy) "Connection options" else "Connect to Mac")
                    }
                    if (!busy && statusText != StatusCatalog.S.DISCONNECTED) {
                        TextButton(onClick = onHelp, modifier = Modifier.fillMaxWidth()) {
                            Text("Troubleshoot connection")
                        }
                    }
                }
            }
        }
    }

    @Composable
    private fun QuickActionsCard(
        clipboardItems: List<AndroidClipboardItem>,
        feedback: String,
        onSendFile: () -> Unit,
        onPushClipboard: () -> Unit,
        onSaveClipboardImage: (AndroidClipboardItem) -> Unit,
    ) {
        Card(Modifier.fillMaxWidth()) {
            Column(
                modifier = Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text("Files and clipboard", style = MaterialTheme.typography.titleMedium)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    FilledTonalButton(
                        onClick = onSendFile,
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_folder),
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(Modifier.width(6.dp))
                        Text("Send file")
                    }
                    OutlinedButton(
                        onClick = onPushClipboard,
                        modifier = Modifier.weight(1f),
                    ) {
                        Text("Push clipboard")
                    }
                }
                if (feedback.isNotBlank()) {
                    Text(
                        feedback,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }
                if (clipboardItems.isNotEmpty()) {
                    HorizontalDivider()
                    Text(
                        "Recent clipboard",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    val recent = clipboardItems.take(5)
                    recent.forEachIndexed { index, item ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(
                                    "${item.source} · ${item.kind.replaceFirstChar { it.uppercase() }}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Text(
                                    item.content.ifBlank { if (item.kind == "image") "Image" else "" },
                                    style = MaterialTheme.typography.bodySmall,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            if (item.kind == "image" && !item.imagePath.isNullOrEmpty()) {
                                TextButton(
                                    onClick = { onSaveClipboardImage(item) },
                                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                                ) {
                                    Text("Save image")
                                }
                            }
                        }
                        if (index < recent.lastIndex) {
                            HorizontalDivider()
                        }
                    }
                }
            }
        }
    }

    @Composable
    private fun SetupCard(pendingCount: Int, onSetup: () -> Unit) {
        val total = OnboardingStateMachine.permissionOrderForFlavor(BuildConfig.IS_FULL_FLAVOR).size.coerceAtLeast(1)
        val complete = (total - pendingCount).coerceIn(0, total)
        Card(Modifier.fillMaxWidth()) {
            Column(
                modifier = Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Device setup", style = MaterialTheme.typography.titleMedium)
                        Text(
                            if (pendingCount == 0) "All features are ready"
                            else "$pendingCount ${if (pendingCount == 1) "step" else "steps"} remaining",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    TextButton(onClick = onSetup) {
                        Text(if (pendingCount == 0) "Review" else "Continue")
                    }
                }
                LinearProgressIndicator(
                    progress = { complete.toFloat() / total },
                    modifier = Modifier.fillMaxWidth(),
                    color = if (pendingCount == 0) MaterialTheme.colorScheme.tertiary
                    else MaterialTheme.colorScheme.primary,
                )
            }
        }
    }

    @Composable
    private fun SettingsScreen(
        accountEmail: String?,
        deviceName: String,
        googleStatus: String,
        onDeviceNameChange: (String) -> Unit,
        onAddressConnect: (String) -> Boolean,
        onGoogleSignIn: () -> Unit,
        onGoogleSignOut: () -> Unit,
        onDeleteAccount: () -> Unit,
        onFeedback: () -> Unit,
        onRunOnboarding: () -> Unit,
        onHelp: () -> Unit,
        onSetup: () -> Unit,
    ) {
        var address by remember { mutableStateOf("") }
        var addressError by remember { mutableStateOf(false) }
        val context = LocalContext.current
        var selectedLanguage by remember { mutableStateOf(LanguageManager.getSelectedCode(context)) }
        var languageMenuExpanded by remember { mutableStateOf(false) }
        ScreenColumn {
            SectionTitle(androidx.compose.ui.res.stringResource(R.string.settings_language_title))
            Card(Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        androidx.compose.ui.res.stringResource(R.string.settings_language_subtitle),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Box {
                        val currentLabel = LanguageManager.SUPPORTED
                            .firstOrNull { it.code == selectedLanguage }?.nativeName ?: "System default"
                        OutlinedButton(
                            onClick = { languageMenuExpanded = true },
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(currentLabel)
                        }
                        DropdownMenu(
                            expanded = languageMenuExpanded,
                            onDismissRequest = { languageMenuExpanded = false },
                        ) {
                            LanguageManager.SUPPORTED.forEach { lang ->
                                DropdownMenuItem(
                                    text = { Text(lang.nativeName) },
                                    onClick = {
                                        languageMenuExpanded = false
                                        selectedLanguage = lang.code
                                        LanguageManager.setLanguage(context, lang.code)
                                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                                            (context as? android.app.Activity)?.recreate()
                                        }
                                    },
                                )
                            }
                        }
                    }
                }
            }
            SectionTitle("Connection")
            Card(Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text("Connect by address", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Use this only when QR pairing and nearby discovery are unavailable.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    OutlinedTextField(
                        value = address,
                        onValueChange = {
                            address = it
                            addressError = false
                        },
                        label = { Text("Mac address") },
                        supportingText = {
                            Text(if (addressError) "Enter the address shown on your Mac" else "IP address, hostname, or relay address")
                        },
                        isError = addressError,
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Button(
                        onClick = { addressError = !onAddressConnect(address.trim()) },
                        enabled = address.isNotBlank(),
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text("Connect") }
                    HorizontalDivider()
                    ListItem(
                        headlineContent = { Text("Connection help") },
                        supportingContent = { Text("Check Wi-Fi, USB, and common setup problems") },
                        modifier = Modifier.clickable(onClick = onHelp),
                    )
                    ListItem(
                        headlineContent = { Text("Permissions and device setup") },
                        supportingContent = { Text("Review access for notifications, control, and files") },
                        modifier = Modifier.clickable(onClick = onSetup),
                    )
                    ListItem(
                        headlineContent = { Text("Run setup guide again") },
                        supportingContent = { Text("Walk through device naming, permissions, and pairing") },
                        modifier = Modifier.clickable(onClick = onRunOnboarding),
                    )
                    if (BuildConfig.ENABLE_ALL_FILES && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        val allFilesGranted = FilePhotosBridge.hasAllFilesAccess()
                        ListItem(
                            headlineContent = { Text("All files access") },
                            supportingContent = {
                                Text(
                                    if (allFilesGranted) "Enabled for full folder and Quick Share browsing"
                                    else "Required for Quick Share, PDFs, ZIPs, and other apps' files"
                                )
                            },
                            modifier = Modifier.clickable {
                                FilePhotosBridge.openAllFilesAccessSettings(context)
                            },
                        )
                    }
                }
            }
            SectionTitle("Account & feedback")
            Card(Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    OutlinedTextField(
                        value = deviceName,
                        onValueChange = { if (it.length <= 40) onDeviceNameChange(it) },
                        label = { Text("Phone name") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    HorizontalDivider()
                    if (accountEmail.isNullOrBlank()) {
                        FilledTonalButton(onClick = onGoogleSignIn, modifier = Modifier.fillMaxWidth()) {
                            Text("Sign in with Google")
                        }
                    } else {
                        Text("Signed in as $accountEmail", style = MaterialTheme.typography.bodyMedium)
                        OutlinedButton(onClick = onGoogleSignOut, modifier = Modifier.fillMaxWidth()) {
                            Text("Sign out")
                        }
                        TextButton(onClick = onDeleteAccount, modifier = Modifier.fillMaxWidth()) {
                            Text("Delete account", color = MaterialTheme.colorScheme.error)
                        }
                    }
                    HorizontalDivider()
                    FilledTonalButton(onClick = onFeedback, modifier = Modifier.fillMaxWidth()) {
                        Text("Rate or send feedback")
                    }
                    if (googleStatus.isNotBlank()) {
                        Text(
                            googleStatus,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                }
            }
            Text(
                "LinkToMac ${BuildConfig.VERSION_NAME} (${BuildConfig.FLAVOR_LABEL})",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable
    private fun ConnectSheet(
        discoveredName: String,
        discoveredAvailable: Boolean,
        onDismiss: () -> Unit,
        onScan: () -> Unit,
        onConnectDiscovered: () -> Unit,
        onConnectUsb: () -> Unit,
        onManual: () -> Unit,
    ) {
        var usbBridgeReady by remember { mutableStateOf(false) }
        LaunchedEffect(Unit) {
            usbBridgeReady = withContext(Dispatchers.IO) {
                probeHost("127.0.0.1", 54921, 700) != null
            }
        }
        ModalBottomSheet(onDismissRequest = onDismiss) {
            SheetColumn {
                SheetHeader(
                    title = "Connect to your Mac",
                    subtitle = "Choose a connection method. QR pairing is the quickest option.",
                )
                Button(onClick = onScan, modifier = Modifier.fillMaxWidth()) {
                    Icon(painterResource(R.drawable.ic_qr), contentDescription = null)
                    Spacer(Modifier.width(8.dp))
                    Text("Scan QR code")
                }
                if (discoveredAvailable) {
                    SheetAction(
                        iconRes = R.drawable.ic_wifi,
                        title = "Connect to nearby Mac",
                        subtitle = discoveredName.removePrefix("LinkToMac-"),
                        onClick = onConnectDiscovered,
                    )
                }
                SheetAction(
                    iconRes = R.drawable.ic_usb,
                    title = "Connect over USB",
                    subtitle = if (usbBridgeReady) "Cable connection is ready"
                    else "Connect a cable and enable USB debugging first",
                    enabled = usbBridgeReady,
                    onClick = onConnectUsb,
                )
                Text(
                    "The first USB connection may ask you to trust this Mac on your phone.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                HorizontalDivider()
                TextButton(onClick = onManual, modifier = Modifier.fillMaxWidth()) {
                    Text("Enter an address manually")
                }
            }
        }
    }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable
    private fun SetupSheet(
        permissions: Map<PermissionKey, Boolean>,
        allFilesGranted: Boolean,
        onDismiss: () -> Unit,
        onPermission: (PermissionKey) -> Unit,
        onAllFilesAccess: () -> Unit,
        onAppInfo: () -> Unit,
    ) {
        val flavorOrder = OnboardingStateMachine.permissionOrderForFlavor(BuildConfig.IS_FULL_FLAVOR)
        val pending = flavorOrder.filter { permissions[it] != true }
        ModalBottomSheet(onDismissRequest = onDismiss) {
            SheetColumn {
                SheetHeader(
                    title = "Device setup",
                    subtitle = if (pending.isEmpty()) "Everything is enabled. You can review any setting below."
                    else "Enable only the features you want. Optional items can be skipped.",
                )
                LinearProgressIndicator(
                    progress = {
                        (flavorOrder.size - pending.size).toFloat() / flavorOrder.size.coerceAtLeast(1)
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
                if (BuildConfig.IS_FULL_FLAVOR && Build.VERSION.SDK_INT >= 33) {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = MaterialTheme.shapes.medium,
                    ) {
                        Column(
                            modifier = Modifier.padding(12.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                "If Android says a setting is restricted, open App info → More → Allow restricted settings, then return here.",
                                style = MaterialTheme.typography.bodySmall,
                            )
                            TextButton(onClick = onAppInfo, contentPadding = PaddingValues(0.dp)) {
                                Text("Open App info")
                            }
                        }
                    }
                }
                flavorOrder.forEach { key ->
                    PermissionRow(
                        key = key,
                        granted = permissions[key] == true,
                        onClick = { onPermission(key) },
                    )
                }
                if (BuildConfig.ENABLE_ALL_FILES && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    OutlinedCard(Modifier.fillMaxWidth()) {
                        ListItem(
                            headlineContent = {
                                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text("All files access", fontWeight = FontWeight.Medium)
                                    Text(
                                        "Optional",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            },
                            supportingContent = {
                                Text("Browse Quick Share downloads, PDFs, ZIPs, and other apps' files from your Mac.")
                            },
                            leadingContent = {
                                Icon(painterResource(R.drawable.ic_folder), contentDescription = null)
                            },
                            trailingContent = {
                                TextButton(onClick = onAllFilesAccess) {
                                    if (allFilesGranted) {
                                        Icon(
                                            painterResource(R.drawable.ic_check),
                                            contentDescription = null,
                                            tint = MaterialTheme.colorScheme.tertiary,
                                            modifier = Modifier.size(18.dp),
                                        )
                                        Spacer(Modifier.width(4.dp))
                                        Text("Manage", color = MaterialTheme.colorScheme.tertiary)
                                    } else {
                                        Text("Set up")
                                    }
                                }
                            },
                        )
                    }
                }
                Button(onClick = onDismiss, modifier = Modifier.fillMaxWidth()) {
                    Text(if (pending.isEmpty()) "Done" else "Finish later")
                }
            }
        }
    }

    @Composable
    private fun PermissionRow(key: PermissionKey, granted: Boolean, onClick: () -> Unit) {
        OutlinedCard(Modifier.fillMaxWidth()) {
            ListItem(
                headlineContent = {
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(permissionTitle(key), fontWeight = FontWeight.Medium)
                        if (key in SettingsIntents.OPTIONAL_KEYS) {
                            Text(
                                "Optional",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                },
                supportingContent = { Text(permissionDescription(key)) },
                leadingContent = {
                    Icon(painterResource(permissionIcon(key)), contentDescription = null)
                },
                trailingContent = {
                    TextButton(onClick = onClick) {
                        if (granted) {
                            Icon(
                                painterResource(R.drawable.ic_check),
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.tertiary,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(Modifier.width(4.dp))
                            Text("Manage", color = MaterialTheme.colorScheme.tertiary)
                        } else {
                            Text("Set up")
                        }
                    }
                },
            )
        }
    }

    private data class ConnectionCheck(val title: String, val passed: Boolean, val detail: String)

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable
    private fun ConnectionHelpSheet(
        targetHost: String,
        onDismiss: () -> Unit,
        onConnectUsb: () -> Unit,
        onDeveloperOptions: () -> Unit,
    ) {
        val checks by produceState<List<ConnectionCheck>?>(null, Unit) {
            value = withContext(Dispatchers.IO) { runConnectionChecks(targetHost) }
        }
        ModalBottomSheet(onDismissRequest = onDismiss) {
            SheetColumn {
                SheetHeader(
                    title = "Connection help",
                    subtitle = "These checks identify the most common local connection problems.",
                )
                val current = checks
                if (current == null) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CircularProgressIndicator(Modifier.size(24.dp))
                        Text("Checking this phone and your Mac…")
                    }
                } else {
                    current.forEach { check ->
                        ListItem(
                            headlineContent = { Text(check.title) },
                            supportingContent = { Text(check.detail) },
                            leadingContent = {
                                Icon(
                                    painterResource(if (check.passed) R.drawable.ic_check else R.drawable.ic_close),
                                    contentDescription = if (check.passed) "Passed" else "Needs attention",
                                    tint = if (check.passed) MaterialTheme.colorScheme.tertiary
                                    else MaterialTheme.colorScheme.error,
                                )
                            },
                        )
                    }
                    val usbReady = current.any { it.title == "USB connection" && it.passed }
                    if (usbReady) {
                        Button(onClick = onConnectUsb, modifier = Modifier.fillMaxWidth()) {
                            Text("Connect over USB")
                        }
                    }
                }
                HorizontalDivider()
                Text("USB setup", style = MaterialTheme.typography.titleMedium)
                Text(
                    "Open Developer options, enable USB debugging, then connect the cable. Accept the trust prompt on your phone.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedButton(onClick = onDeveloperOptions, modifier = Modifier.fillMaxWidth()) {
                    Text("Open Developer options")
                }
                Text(
                    "Away from home? Use the remote QR code in the Mac app instead.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }

    private fun runConnectionChecks(targetHost: String): List<ConnectionCheck> {
        val results = mutableListOf<ConnectionCheck>()
        val phoneIp = localIpv4()
        results += ConnectionCheck(
            "Wi-Fi network",
            phoneIp != null,
            if (phoneIp != null) "This phone is connected to Wi-Fi" else "Connect this phone to Wi-Fi or use USB",
        )
        if (targetHost.isNotBlank()) {
            val reachable = probeHost(targetHost, 54921, 1_500) != null
            results += ConnectionCheck(
                "Mac availability",
                reachable,
                if (reachable) "LinkToMac is answering on your Mac" else "Open LinkToMac on your Mac and check that both devices use the same network",
            )
            if (phoneIp != null && !reachable) {
                val sameNetwork = sameSubnet(phoneIp, targetHost)
                results += ConnectionCheck(
                    "Shared network",
                    sameNetwork,
                    if (sameNetwork) "Both devices appear to be on the same network"
                    else "The devices appear to be on different networks. Use a remote QR code.",
                )
            }
        }
        val usbReady = probeHost("127.0.0.1", 54921, 700) != null
        results += ConnectionCheck(
            "USB connection",
            usbReady,
            if (usbReady) "A Mac is ready at the other end of the cable"
            else "No USB bridge found. Check the cable, USB debugging, and the Mac app.",
        )
        return results
    }

    @Composable
    private fun ScreenColumn(content: @Composable () -> Unit) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .widthIn(max = 640.dp)
                .padding(horizontal = 20.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            content = { content() },
        )
    }

    @Composable
    private fun SheetColumn(content: @Composable () -> Unit) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(start = 24.dp, end = 24.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            content = { content() },
        )
    }

    @Composable
    private fun SheetHeader(title: String, subtitle: String) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
            Text(subtitle, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }

    @Composable
    private fun SectionTitle(title: String) {
        Text(
            title,
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.padding(top = 4.dp),
        )
    }

    @Composable
    private fun FeatureRow(iconRes: Int, title: String, description: String) {
        ListItem(
            headlineContent = { Text(title) },
            supportingContent = { Text(description) },
            leadingContent = {
                Icon(
                    painterResource(iconRes),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                )
            },
        )
    }

    @Composable
    private fun SheetAction(
        iconRes: Int,
        title: String,
        subtitle: String,
        enabled: Boolean = true,
        onClick: () -> Unit,
    ) {
        OutlinedCard(
            onClick = onClick,
            enabled = enabled,
            modifier = Modifier.fillMaxWidth(),
        ) {
            ListItem(
                headlineContent = { Text(title) },
                supportingContent = { Text(subtitle) },
                leadingContent = { Icon(painterResource(iconRes), contentDescription = null) },
            )
        }
    }

    private fun permissionTitle(key: PermissionKey): String = when (key) {
        PermissionKey.NOTIFICATIONS_ACCESS -> "Notification access"
        PermissionKey.ACCESSIBILITY -> "Remote control"
        PermissionKey.BATTERY -> "Background connection"
        PermissionKey.CAMERA_MIC -> "Camera and microphone"
        PermissionKey.COMMS_SMS_PHONE -> "Calls, messages, and contacts"
        PermissionKey.FILES -> "Files and photos"
    }

    private fun permissionDescription(key: PermissionKey): String = when (key) {
        PermissionKey.NOTIFICATIONS_ACCESS -> "Show phone notifications on your Mac and support inline replies."
        PermissionKey.ACCESSIBILITY -> "Allow taps, typing, scrolling, and screen capture from your Mac."
        PermissionKey.BATTERY -> "Keep the connection reliable when the phone screen is off."
        PermissionKey.CAMERA_MIC -> "Use the phone camera and microphone from your Mac."
        PermissionKey.COMMS_SMS_PHONE -> "Read and send messages and manage calls on your Mac."
        PermissionKey.FILES -> "Browse and transfer photos and files between devices."
    }

    private fun permissionIcon(key: PermissionKey): Int = when (key) {
        PermissionKey.NOTIFICATIONS_ACCESS -> R.drawable.ic_bell
        PermissionKey.ACCESSIBILITY -> R.drawable.ic_accessibility
        PermissionKey.BATTERY -> R.drawable.ic_battery
        PermissionKey.CAMERA_MIC -> R.drawable.ic_link
        PermissionKey.COMMS_SMS_PHONE -> R.drawable.ic_chat
        PermissionKey.FILES -> R.drawable.ic_folder
    }

    private fun runtimePermissionsFor(key: PermissionKey): Array<String> = when (key) {
        PermissionKey.CAMERA_MIC -> arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)
        PermissionKey.COMMS_SMS_PHONE -> arrayOf(
            Manifest.permission.SEND_SMS,
            Manifest.permission.READ_SMS,
            Manifest.permission.RECEIVE_SMS,
            Manifest.permission.READ_CONTACTS,
            Manifest.permission.READ_CALL_LOG,
            Manifest.permission.READ_PHONE_STATE,
            Manifest.permission.ANSWER_PHONE_CALLS,
            Manifest.permission.CALL_PHONE,
        )
        PermissionKey.FILES -> when {
            Build.VERSION.SDK_INT >= 34 -> arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
                Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
            )
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
            )
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        else -> emptyArray()
    }

    private fun probeHost(host: String, port: Int, timeoutMs: Int): Long? = try {
        val started = System.currentTimeMillis()
        java.net.Socket().use { socket ->
            socket.connect(java.net.InetSocketAddress(host, port), timeoutMs)
        }
        System.currentTimeMillis() - started
    } catch (_: Exception) {
        null
    }

    private fun localIpv4(): String? = try {
        java.util.Collections.list(java.net.NetworkInterface.getNetworkInterfaces())
            .flatMap { java.util.Collections.list(it.inetAddresses) }
            .firstOrNull { it is java.net.Inet4Address && it.isSiteLocalAddress }
            ?.hostAddress
    } catch (_: Exception) {
        null
    }

    private fun sameSubnet(a: String, b: String): Boolean {
        val left = a.split(".")
        val right = b.split(".")
        return left.size == 4 && right.size == 4 && left.take(3) == right.take(3)
    }

    private fun handleIncomingShareIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        if ((action == Intent.ACTION_SEND || action == Intent.ACTION_SEND_MULTIPLE) &&
            !CloudSessionSync.get(this).isSignedIn()
        ) {
            android.widget.Toast.makeText(
                this,
                "Please sign in to LinkToMac first to send items to your Mac.",
                android.widget.Toast.LENGTH_SHORT,
            ).show()
            return
        }
        when (action) {
            Intent.ACTION_SEND -> {
                val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (!sharedText.isNullOrBlank()) {
                    val trimmed = sharedText.trim()
                    if (ClipboardHistoryStore.isValidWebUrl(trimmed)) {
                        ClipboardHistoryStore.record(this, trimmed, isUrl = true, source = "Android", kind = "url")
                        LinkConnectionService.runWhenAuthenticated { service ->
                            service.sendRawFrame(
                                WireProtocol.packJson("URL_HANDOFF", mapOf("url" to trimmed))
                            )
                        }
                    } else {
                        ClipboardHistoryStore.record(this, sharedText, isUrl = false, source = "Android", kind = "text")
                        LinkConnectionService.runWhenAuthenticated { _ ->
                            ClipboardManagerBridge.sendClipboardToMac(sharedText)
                        }
                    }
                }
                val streamUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, android.net.Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra<android.net.Uri>(Intent.EXTRA_STREAM)
                }
                streamUri?.let(::shareUriToMac)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, android.net.Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableArrayListExtra<android.net.Uri>(Intent.EXTRA_STREAM)
                }
                uris?.forEach(::shareUriToMac)
            }
        }
    }

    private fun isTransientWarningStatus(statusText: String): Boolean {
        if (statusText.isBlank()) return false
        return when (statusText) {
            StatusCatalog.S.DISCONNECTED,
            StatusCatalog.S.CONNECTING,
            StatusCatalog.S.RECONNECTING,
            StatusCatalog.S.CONNECTION_LOST,
            StatusCatalog.S.WAITING_APPROVAL,
            StatusCatalog.S.WAITING_MAC,
            StatusCatalog.S.CONNECTED_USB,
            StatusCatalog.S.CONNECTED_WIFI,
            StatusCatalog.S.CONNECTED_INTERNET,
            StatusCatalog.S.CONNECTED_GENERIC,
            StatusCatalog.S.PAIRED,
            StatusCatalog.S.CABLE_DETECTED,
            -> false
            else -> true
        }
    }

    private fun cleanupStaleShareCache() {
        Thread {
            try {
                val cutoffMs = System.currentTimeMillis() - 10 * 60 * 1000L
                cacheDir.listFiles { file ->
                    file.isFile && file.name.startsWith("share_") && file.lastModified() < cutoffMs
                }?.forEach { file ->
                    runCatching { file.delete() }
                }
            } catch (_: Exception) {}
        }.start()
    }

    private fun shareUriToMac(uri: android.net.Uri) {
        val appCtx = applicationContext
        Thread {
            try {
                var rawName = ""
                try {
                    contentResolver.query(
                        uri,
                        arrayOf(android.provider.OpenableColumns.DISPLAY_NAME),
                        null,
                        null,
                        null
                    )?.use { cursor ->
                        val nameIndex = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                        if (nameIndex != -1 && cursor.moveToFirst() && !cursor.isNull(nameIndex)) {
                            rawName = cursor.getString(nameIndex).orEmpty()
                        }
                    }
                } catch (_: Exception) {}
                val fileName = FilePhotosBridge.sanitizeFileName(
                    rawName.ifBlank { uri.lastPathSegment.orEmpty() },
                    "shared_${System.currentTimeMillis()}"
                )

                val claimed = AtomicBoolean(false)
                val startedDirect = CountDownLatch(1)
                LinkConnectionService.runWhenAuthenticated {
                    if (claimed.compareAndSet(false, true)) {
                        startedDirect.countDown()
                        FilePhotosBridge.streamUriToMac(appCtx, uri, fileName, "true")
                    }
                }

                // Wait briefly for authentication so live shares stream directly
                // without duplicating large files into cacheDir. If still offline
                // after 3s, spool into a temp file (temporary ACTION_SEND read
                // grants may expire once the activity exits) and always delete it.
                if (startedDirect.await(3, TimeUnit.SECONDS)) return@Thread
                if (!claimed.compareAndSet(false, true)) return@Thread

                val input = try {
                    contentResolver.openInputStream(uri)
                } catch (e: Exception) {
                    Log.w("MainActivity", "Failed opening shared URI for fallback copy: ${e.message}")
                    null
                }
                if (input == null) {
                    LinkConnectionService.statusMessage = StatusCatalog.S.CONTENT_READ_FAILED
                    return@Thread
                }

                val uniquePrefix = "share_${System.currentTimeMillis()}_${UUID.randomUUID().toString().take(8)}_"
                val tempFile = java.io.File(cacheDir, "$uniquePrefix$fileName")
                try {
                    input.use { src ->
                        java.io.FileOutputStream(tempFile).use { dst -> src.copyTo(dst) }
                    }
                } catch (e: Exception) {
                    runCatching { tempFile.delete() }
                    Log.w("MainActivity", "Failed spooling shared URI to cache: ${e.message}")
                    LinkConnectionService.statusMessage = StatusCatalog.S.CONTENT_READ_FAILED
                    return@Thread
                }

                LinkConnectionService.runWhenAuthenticated {
                    try {
                        FilePhotosBridge.streamFileToMac(
                            tempFile.absolutePath,
                            fileName,
                            "true",
                            allowInternalCache = true
                        )
                    } finally {
                        runCatching { tempFile.delete() }
                    }
                }
            } catch (e: Exception) {
                Log.w("MainActivity", "Failed to share URI to Mac: ${e.message}")
                LinkConnectionService.statusMessage = StatusCatalog.S.CONTENT_READ_FAILED
            }
        }.start()
    }

    private fun triggerConnect(host: String, port: Int, token: String, macName: String = "", mode: String = "") {
        startService(Intent(this, LinkConnectionService::class.java).apply {
            action = "CONNECT_HOST"
            putExtra("host", host)
            putExtra("port", port)
            putExtra("token", token)
            putExtra("macName", macName)
            putExtra("mode", mode)
        })
    }
}
