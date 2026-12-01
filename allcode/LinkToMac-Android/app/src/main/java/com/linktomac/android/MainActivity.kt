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
import androidx.compose.ui.unit.dp
import com.google.android.gms.auth.api.signin.GoogleSignIn
import com.google.android.gms.auth.api.signin.GoogleSignInOptions
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONObject

class MainActivity : ComponentActivity() {

    private var requestScreenCapture: (() -> Unit)? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        startForegroundService(Intent(this, LinkConnectionService::class.java))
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
        if (!CloudSessionSync.get(this).shouldRequestScreenCapture()) return
        try {
            requestScreenCapture?.invoke()
        } catch (e: Exception) {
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
        var accountEmail by remember { mutableStateOf(CloudSessionSync.get(applicationContext).currentUserEmail()) }
        var googleStatus by remember { mutableStateOf("") }
        var showConnect by remember { mutableStateOf(false) }
        var showSetup by remember { mutableStateOf(false) }
        var showHelp by remember { mutableStateOf(false) }
        var journeyAutoFired by remember { mutableStateOf(false) }
        var pollCount by remember { mutableIntStateOf(0) }

        fun connect(host: String, port: Int, token: String = tokenInput, name: String = "", mode: String = "") {
            tokenInput = token
            selectedTab = AppTab.HOME
            showConnect = false
            triggerConnect(host, port, token, name, mode)
        }

        val projectionLauncher = rememberLauncherForActivityResult(
            ActivityResultContracts.StartActivityForResult()
        ) { result ->
            if (result.resultCode == RESULT_OK && result.data != null) {
                try {
                    if (Build.VERSION.SDK_INT >= 34) {
                        LinkConnectionService.instance?.beginMediaProjectionForeground()
                    }
                    val manager = getSystemService(MEDIA_PROJECTION_SERVICE)
                        as android.media.projection.MediaProjectionManager
                    ScreenCameraStreamer.activeMediaProjection =
                        manager.getMediaProjection(result.resultCode, result.data!!)
                    CloudSessionSync.get(applicationContext).startRemoteVideo()
                } catch (e: Exception) {
                    Log.w("MainActivity", "Screen capture setup failed: ${e.message}")
                    LinkConnectionService.statusMessage = "Screen capture setup failed — relay video is off"
                }
            } else {
                CloudSessionSync.get(applicationContext).pendingRemoteVideo = false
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
        }

        val googleLauncher = rememberLauncherForActivityResult(
            ActivityResultContracts.StartActivityForResult()
        ) { result ->
            try {
                val account = GoogleSignIn.getSignedInAccountFromIntent(result.data)
                    .getResult(com.google.android.gms.common.api.ApiException::class.java)
                val idToken = account?.idToken
                if (idToken == null) {
                    googleStatus = "Sign-in returned no token. Local connections still work."
                } else {
                    CloudSessionSync.get(applicationContext).signInWithGoogle(
                        idToken,
                        onSuccess = {
                            googleStatus = ""
                            accountEmail = CloudSessionSync.get(applicationContext).currentUserEmail()
                        },
                        onError = { googleStatus = it },
                    )
                }
            } catch (_: Exception) {
                googleStatus = "Sign-in was cancelled or failed. Local connections still work."
            }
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
                    val manager = getSystemService(BATTERY_SERVICE) as BatteryManager
                    val capacity = manager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
                    batteryPct = if (capacity in 1..100) capacity else -1
                    batteryCharging = manager.isCharging
                    accountEmail = CloudSessionSync.get(applicationContext).currentUserEmail()
                }
                if (connected && !journeyAutoFired && !prefs.getBoolean("setup_wizard_done", false)) {
                    journeyAutoFired = true
                    showSetup = true
                }
                if (CloudSessionSync.get(applicationContext).shouldRequestScreenCapture()) {
                    requestScreenCapture?.invoke()
                }
                pollCount++
                delay(1_000)
            }
        }

        val pendingCount = SettingsIntents.pendingSteps(permissions).size
        val busy = statusText.startsWith("Connecting") ||
            statusText.startsWith("Reconnecting") ||
            statusText.startsWith("Waiting") ||
            statusText.startsWith("Cable detected")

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
                        onConnect = { showConnect = true },
                        onConnectDiscovered = {
                            connect(discoveredHost, discoveredPort, name = discoveredName)
                        },
                        onDisconnect = {
                            startService(Intent(this@MainActivity, LinkConnectionService::class.java).apply {
                                action = "DISCONNECT"
                            })
                        },
                        onSetup = { showSetup = true },
                        onHelp = { showHelp = true },
                    )
                    AppTab.SETTINGS -> SettingsScreen(
                        accountEmail = accountEmail,
                        googleStatus = googleStatus,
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
                        onGoogleSignIn = {
                            try {
                                val options = GoogleSignInOptions.Builder(GoogleSignInOptions.DEFAULT_SIGN_IN)
                                    .requestIdToken(getString(R.string.default_web_client_id))
                                    .requestEmail()
                                    .build()
                                googleLauncher.launch(GoogleSignIn.getClient(this@MainActivity, options).signInIntent)
                            } catch (e: Exception) {
                                Log.w("MainActivity", "Google sign-in launch failed: ${e.message}")
                                googleStatus = "Google services are unavailable. Local connections still work."
                            }
                        },
                        onGoogleSignOut = {
                            CloudSessionSync.get(applicationContext).signOut()
                            try {
                                val options = GoogleSignInOptions.Builder(GoogleSignInOptions.DEFAULT_SIGN_IN)
                                    .requestIdToken(getString(R.string.default_web_client_id))
                                    .requestEmail()
                                    .build()
                                GoogleSignIn.getClient(applicationContext, options).signOut()
                            } catch (_: Exception) {}
                            accountEmail = null
                            googleStatus = ""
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
                    connect(discoveredHost, discoveredPort, name = discoveredName)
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
                onDismiss = {
                    showSetup = false
                    prefs.edit().putBoolean("setup_wizard_done", true).apply()
                    permissions = SettingsIntents.permissionStates(context)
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
        onConnect: () -> Unit,
        onConnectDiscovered: () -> Unit,
        onDisconnect: () -> Unit,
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
                onHelp = onHelp,
            )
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
    private fun SetupCard(pendingCount: Int, onSetup: () -> Unit) {
        val total = SettingsIntents.PERMISSION_ORDER.size
        val complete = total - pendingCount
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
        googleStatus: String,
        onAddressConnect: (String) -> Boolean,
        onGoogleSignIn: () -> Unit,
        onGoogleSignOut: () -> Unit,
        onHelp: () -> Unit,
        onSetup: () -> Unit,
    ) {
        var address by remember { mutableStateOf("") }
        var addressError by remember { mutableStateOf(false) }
        ScreenColumn {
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
                }
            }
            SectionTitle("Remote access")
            Card(Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text("Google cloud sync", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Optional. Sign in to discover relay sessions across different networks. Local QR and USB pairing never require an account.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (accountEmail.isNullOrBlank()) {
                        FilledTonalButton(onClick = onGoogleSignIn, modifier = Modifier.fillMaxWidth()) {
                            Text("Sign in with Google")
                        }
                    } else {
                        Text("Signed in as $accountEmail", style = MaterialTheme.typography.bodyMedium)
                        OutlinedButton(onClick = onGoogleSignOut, modifier = Modifier.fillMaxWidth()) {
                            Text("Sign out")
                        }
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
                "LinkToMac 1.63 · Local connections stay between your devices.",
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
            while (true) {
                usbBridgeReady = withContext(Dispatchers.IO) {
                    probeHost("127.0.0.1", 54921, 700) != null
                }
                delay(2_000)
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
        onDismiss: () -> Unit,
        onPermission: (PermissionKey) -> Unit,
        onAppInfo: () -> Unit,
    ) {
        val pending = SettingsIntents.pendingSteps(permissions)
        ModalBottomSheet(onDismissRequest = onDismiss) {
            SheetColumn {
                SheetHeader(
                    title = "Device setup",
                    subtitle = if (pending.isEmpty()) "Everything is enabled. You can review any setting below."
                    else "Enable only the features you want. Optional items can be skipped.",
                )
                LinearProgressIndicator(
                    progress = {
                        (SettingsIntents.PERMISSION_ORDER.size - pending.size).toFloat() /
                            SettingsIntents.PERMISSION_ORDER.size
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
                if (Build.VERSION.SDK_INT >= 33) {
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
                SettingsIntents.PERMISSION_ORDER.forEach { key ->
                    PermissionRow(
                        key = key,
                        granted = permissions[key] == true,
                        onClick = { onPermission(key) },
                    )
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
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(permissionTitle(key), fontWeight = FontWeight.Medium)
                        if (key in SettingsIntents.OPTIONAL_KEYS) {
                            Text(
                                "  · Optional",
                                style = MaterialTheme.typography.bodySmall,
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
                            )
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
        val checks by produceState<List<ConnectionCheck>?>(null, targetHost) {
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
            Manifest.permission.READ_CONTACTS,
            Manifest.permission.READ_PHONE_STATE,
            Manifest.permission.ANSWER_PHONE_CALLS,
            Manifest.permission.CALL_PHONE,
        )
        PermissionKey.FILES -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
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
        when (intent.action ?: return) {
            Intent.ACTION_SEND -> {
                val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (!sharedText.isNullOrBlank()) {
                    ClipboardManagerBridge.sendClipboardToMac(sharedText)
                    val trimmed = sharedText.trim()
                    if (trimmed.startsWith("http://", true) || trimmed.startsWith("https://", true)) {
                        LinkConnectionService.instance?.sendRawFrame(
                            WireProtocol.packJson("URL_HANDOFF", mapOf("url" to trimmed))
                        )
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

    private fun shareUriToMac(uri: android.net.Uri) {
        Thread {
            try {
                var fileName = "shared_${System.currentTimeMillis()}"
                contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    val nameIndex = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                    if (nameIndex != -1 && cursor.moveToFirst()) {
                        cursor.getString(nameIndex)?.let { fileName = it }
                    }
                }
                fileName = fileName.substringAfterLast('/').substringAfterLast('\\').trim()
                    .ifBlank { "shared_${System.currentTimeMillis()}" }
                val tempFile = java.io.File(cacheDir, "share_${System.currentTimeMillis()}_$fileName")
                contentResolver.openInputStream(uri)?.use { input ->
                    java.io.FileOutputStream(tempFile).use { output -> input.copyTo(output) }
                }
                FilePhotosBridge.streamFileToMac(tempFile.absolutePath, fileName, "true")
            } catch (e: Exception) {
                Log.w("MainActivity", "Failed to share URI to Mac: ${e.message}")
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
