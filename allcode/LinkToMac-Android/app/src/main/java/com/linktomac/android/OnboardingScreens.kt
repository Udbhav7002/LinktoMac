package com.linktomac.android

import android.os.Build
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress
import java.net.Socket

@Composable
fun OnboardingHost(
    currentStep: OnboardingStep,
    mode: OnboardingMode,
    isSignedIn: Boolean,
    accountEmail: String?,
    accountName: String?,
    authBusy: Boolean,
    authError: String,
    deviceName: String,
    permissions: Map<PermissionKey, Boolean>,
    postNotificationsGranted: Boolean,
    allFilesGranted: Boolean,
    connected: Boolean,
    connectedMacName: String,
    discoveredHost: String,
    discoveredPort: Int,
    discoveredName: String,
    onStepChange: (OnboardingStep) -> Unit,
    onGoogleSignIn: () -> Unit,
    onDeviceNameChange: (String) -> Unit,
    onRequestPostNotifications: () -> Unit,
    onRequestPermission: (PermissionKey) -> Unit,
    onAllFilesAccess: () -> Unit,
    onOpenAppInfo: () -> Unit,
    onScanQr: () -> Unit,
    onConnectDiscovered: (String, Int, String) -> Unit,
    onConnectUsb: () -> Unit,
    onConnectManual: (String) -> Boolean,
    onRefreshPermissions: () -> Unit,
    onComplete: () -> Unit,
    onCancelReopen: () -> Unit,
) {
    val lifecycleOwner = LocalLifecycleOwner.current
    val context = LocalContext.current
    var disclosureKey by remember { mutableStateOf<PermissionKey?>(null) }
    var showAllFilesDisclosure by remember { mutableStateOf(false) }

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                onRefreshPermissions()
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background,
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding(),
            contentAlignment = Alignment.TopCenter,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .widthIn(max = 640.dp)
                    .padding(horizontal = 20.dp, vertical = 12.dp),
            ) {
                // Header with step progress bar
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        if (mode == OnboardingMode.ADD_CONNECTION) "Connect a Mac"
                        else "Step ${OnboardingStateMachine.stepNumber(currentStep)} of ${OnboardingStep.FLOW_ORDER.size}",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Spacer(Modifier.weight(1f))
                    if (mode != OnboardingMode.FIRST_LAUNCH && isSignedIn) {
                        TextButton(onClick = onCancelReopen) {
                            Text("Close")
                        }
                    }
                }
                if (mode != OnboardingMode.ADD_CONNECTION) {
                    LinearProgressIndicator(
                        progress = { OnboardingStateMachine.progressFraction(currentStep) },
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 4.dp, bottom = 12.dp),
                    )
                }

                // Scrollable step content
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    when (currentStep) {
                        OnboardingStep.WELCOME -> OnboardingWelcomeContent(context)
                        OnboardingStep.ACCOUNT -> OnboardingAccountContent(
                            isSignedIn = isSignedIn,
                            accountEmail = accountEmail,
                            accountName = accountName,
                            authBusy = authBusy,
                            authError = authError,
                            onGoogleSignIn = onGoogleSignIn,
                        )
                        OnboardingStep.DEVICE_NAME -> OnboardingDeviceNameContent(
                            deviceName = deviceName,
                            onDeviceNameChange = onDeviceNameChange,
                        )
                        OnboardingStep.PERMISSIONS -> OnboardingPermissionsContent(
                            permissions = permissions,
                            postNotificationsGranted = postNotificationsGranted,
                            allFilesGranted = allFilesGranted,
                            onRequestPostNotifications = onRequestPostNotifications,
                            onTapPermission = { key ->
                                if (permissions[key] != true && OnboardingStateMachine.requiresProminentDisclosure(key)) {
                                    disclosureKey = key
                                } else {
                                    onRequestPermission(key)
                                }
                            },
                            onTapAllFiles = {
                                if (!allFilesGranted) showAllFilesDisclosure = true
                                else onAllFilesAccess()
                            },
                            onOpenAppInfo = onOpenAppInfo,
                        )
                        OnboardingStep.PAIRING -> OnboardingPairingContent(
                            connected = connected,
                            connectedMacName = connectedMacName,
                            discoveredHost = discoveredHost,
                            discoveredPort = discoveredPort,
                            discoveredName = discoveredName,
                            onScanQr = onScanQr,
                            onConnectDiscovered = onConnectDiscovered,
                            onConnectUsb = onConnectUsb,
                            onConnectManual = onConnectManual,
                        )
                        OnboardingStep.READY, OnboardingStep.COMPLETED -> OnboardingReadyContent(
                            accountEmail = accountEmail,
                            deviceName = deviceName,
                            connected = connected,
                            connectedMacName = connectedMacName,
                            permissions = permissions,
                            postNotificationsGranted = postNotificationsGranted,
                            onFixPermissions = { onStepChange(OnboardingStep.PERMISSIONS) },
                        )
                    }
                    Spacer(Modifier.size(8.dp))
                }

                // Sticky bottom navigation bar
                HorizontalDivider(modifier = Modifier.padding(vertical = 8.dp))
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(bottom = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (currentStep != OnboardingStep.WELCOME && mode != OnboardingMode.ADD_CONNECTION) {
                        OutlinedButton(onClick = { onStepChange(OnboardingStateMachine.previousStep(currentStep)) }) {
                            Text("Back")
                        }
                    }
                    Spacer(Modifier.weight(1f))
                    when (currentStep) {
                        OnboardingStep.WELCOME -> {
                            Button(onClick = { onStepChange(OnboardingStep.ACCOUNT) }) {
                                Text("Get started")
                            }
                        }
                        OnboardingStep.ACCOUNT -> {
                            if (isSignedIn) {
                                Button(onClick = { onStepChange(OnboardingStep.DEVICE_NAME) }) {
                                    Text("Continue")
                                }
                            } else {
                                Text(
                                    "Sign in above to continue",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        OnboardingStep.DEVICE_NAME -> {
                            Button(onClick = { onStepChange(OnboardingStep.PERMISSIONS) }) {
                                Text("Continue")
                            }
                        }
                        OnboardingStep.PERMISSIONS -> {
                            TextButton(onClick = { onStepChange(OnboardingStep.PAIRING) }) {
                                Text("Skip for now")
                            }
                            Button(onClick = { onStepChange(OnboardingStep.PAIRING) }) {
                                Text("Continue")
                            }
                        }
                        OnboardingStep.PAIRING -> {
                            TextButton(
                                onClick = {
                                    if (mode == OnboardingMode.ADD_CONNECTION) onCancelReopen()
                                    else onStepChange(OnboardingStep.READY)
                                }
                            ) {
                                Text(if (connected) "Done" else "Pair later")
                            }
                            if (mode != OnboardingMode.ADD_CONNECTION) {
                                Button(onClick = { onStepChange(OnboardingStep.READY) }) {
                                    Text("Continue")
                                }
                            }
                        }
                        OnboardingStep.READY, OnboardingStep.COMPLETED -> {
                            Button(onClick = onComplete) {
                                Text("Open LinkToMac")
                            }
                        }
                    }
                }
            }
        }
    }

    disclosureKey?.let { key ->
        val (title, body) = OnboardingStateMachine.disclosureText(key)
        AlertDialog(
            onDismissRequest = { disclosureKey = null },
            title = { Text(title) },
            text = { Text(body) },
            confirmButton = {
                Button(onClick = {
                    val target = key
                    disclosureKey = null
                    onRequestPermission(target)
                }) {
                    Text("Agree & Continue")
                }
            },
            dismissButton = {
                TextButton(onClick = { disclosureKey = null }) {
                    Text("Not now")
                }
            },
        )
    }

    if (showAllFilesDisclosure) {
        AlertDialog(
            onDismissRequest = { showAllFilesDisclosure = false },
            title = { Text(OnboardingStateMachine.ALL_FILES_DISCLOSURE_TITLE) },
            text = { Text(OnboardingStateMachine.ALL_FILES_DISCLOSURE_BODY) },
            confirmButton = {
                Button(onClick = {
                    showAllFilesDisclosure = false
                    onAllFilesAccess()
                }) {
                    Text("Agree & Continue")
                }
            },
            dismissButton = {
                TextButton(onClick = { showAllFilesDisclosure = false }) {
                    Text("Not now")
                }
            },
        )
    }
}

@Composable
private fun OnboardingWelcomeContent(context: android.content.Context) {
    var selectedLanguage by remember { mutableStateOf(LanguageManager.getSelectedCode(context)) }
    var langExpanded by remember { mutableStateOf(false) }

    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Surface(
                shape = CircleShape,
                color = MaterialTheme.colorScheme.primaryContainer,
                modifier = Modifier.size(56.dp),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        painterResource(R.drawable.ic_link),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onPrimaryContainer,
                        modifier = Modifier.size(28.dp),
                    )
                }
            }
            Spacer(Modifier.weight(1f))
            Box {
                val label = LanguageManager.SUPPORTED
                    .firstOrNull { it.code == selectedLanguage }?.nativeName ?: "System default"
                OutlinedButton(onClick = { langExpanded = true }) {
                    Text(label)
                }
                DropdownMenu(
                    expanded = langExpanded,
                    onDismissRequest = { langExpanded = false },
                ) {
                    LanguageManager.SUPPORTED.forEach { lang ->
                        DropdownMenuItem(
                            text = { Text(lang.nativeName) },
                            onClick = {
                                langExpanded = false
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
        Text(
            "Welcome to LinkToMac",
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold,
        )
        Text(
            "Connect your Android phone to your Mac for screen mirroring, files, photos, clipboard, and calls.",
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Card(Modifier.fillMaxWidth()) {
            ListItem(
                headlineContent = { Text("Pair in seconds") },
                supportingContent = { Text("Use QR code, local Wi-Fi, USB cable, or remote relay.") },
                leadingContent = { Icon(painterResource(R.drawable.ic_qr), contentDescription = null) },
            )
            HorizontalDivider(Modifier.padding(horizontal = 16.dp))
            ListItem(
                headlineContent = { Text("Signed-in device sync") },
                supportingContent = { Text("One Google account connects your phones and Macs securely.") },
                leadingContent = { Icon(painterResource(R.drawable.ic_check), contentDescription = null) },
            )
            HorizontalDivider(Modifier.padding(horizontal = 16.dp))
            ListItem(
                headlineContent = { Text("Direct media & control") },
                supportingContent = {
                    Text(
                        if (BuildConfig.IS_FULL_FLAVOR)
                            "Full build: mirroring, touch control, notifications, SMS, and all files."
                        else
                            "Companion build: Play Protect-friendly screen view, media, camera, and clipboard."
                    )
                },
                leadingContent = { Icon(painterResource(R.drawable.ic_folder), contentDescription = null) },
            )
        }
        Text(
            "An account is required to use LinkToMac so we can track linked devices, app reliability statistics, and feedback.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun GoogleGMark(modifier: Modifier = Modifier) {
    Canvas(modifier = modifier.size(18.dp)) {
        val stroke = size.minDimension * 0.19f
        val inset = stroke / 2f
        val arcSize = Size(size.width - stroke, size.height - stroke)
        val topLeft = Offset(inset, inset)
        val style = Stroke(width = stroke, cap = StrokeCap.Butt)
        // Red (top), Yellow (left), Green (bottom), Blue (right + crossbar)
        drawArc(Color(0xFFEA4335), startAngle = -140f, sweepAngle = 100f, useCenter = false, topLeft = topLeft, size = arcSize, style = style)
        drawArc(Color(0xFFFBBC05), startAngle = 140f, sweepAngle = 80f, useCenter = false, topLeft = topLeft, size = arcSize, style = style)
        drawArc(Color(0xFF34A853), startAngle = 40f, sweepAngle = 100f, useCenter = false, topLeft = topLeft, size = arcSize, style = style)
        drawArc(Color(0xFF4285F4), startAngle = -10f, sweepAngle = 52f, useCenter = false, topLeft = topLeft, size = arcSize, style = style)
        drawLine(
            color = Color(0xFF4285F4),
            start = Offset(size.width * 0.50f, size.height * 0.50f),
            end = Offset(size.width * 0.94f, size.height * 0.50f),
            strokeWidth = stroke,
            cap = StrokeCap.Butt,
        )
    }
}

@Composable
private fun OnboardingAccountContent(
    isSignedIn: Boolean,
    accountEmail: String?,
    accountName: String?,
    authBusy: Boolean,
    authError: String,
    onGoogleSignIn: () -> Unit,
) {
    Column(
        modifier = Modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = MaterialTheme.colorScheme.primaryContainer,
            modifier = Modifier.size(56.dp),
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    painterResource(R.drawable.ic_link),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onPrimaryContainer,
                    modifier = Modifier.size(28.dp),
                )
            }
        }
        Text(
            "Sign in to LinkToMac",
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold,
            textAlign = TextAlign.Center,
        )
        Text(
            "Use the same Google account on your phone and Mac so only your devices can pair.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
        ElevatedCard(Modifier.fillMaxWidth()) {
            Column(
                modifier = Modifier.padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                if (isSignedIn) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_check),
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.tertiary,
                            modifier = Modifier.size(28.dp),
                        )
                        Column {
                            Text(
                                accountName?.ifBlank { "Signed in" } ?: "Signed in",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                accountEmail.orEmpty(),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    Text(
                        "Account verified. Tap Continue below to name this phone.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    // Official Google Sign-In styling (#FFFFFF fill, 1dp #747775 stroke, #1F1F1F text, 4-color G)
                    Surface(
                        onClick = onGoogleSignIn,
                        enabled = !authBusy,
                        shape = CircleShape,
                        color = Color.White,
                        border = BorderStroke(1.dp, Color(0xFF747775)),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.Center,
                        ) {
                            if (authBusy) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(18.dp),
                                    strokeWidth = 2.dp,
                                    color = Color(0xFF1F1F1F),
                                )
                                Spacer(Modifier.width(10.dp))
                                Text("Signing in…", color = Color(0xFF1F1F1F), fontWeight = FontWeight.Medium)
                            } else {
                                GoogleGMark()
                                Spacer(Modifier.width(10.dp))
                                Text("Sign in with Google", color = Color(0xFF1F1F1F), fontWeight = FontWeight.Medium)
                            }
                        }
                    }
                    Text(
                        "We store your Google email, display name, device model, app version, setup progress, and lightweight usage/error stats. Delete your account anytime in Settings.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                    )
                }
                if (authError.isNotBlank()) {
                    Text(
                        authError,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }
            }
        }
        Text(
            "Internet is needed once to sign in. After signing in, your session stays active even offline.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun OnboardingDeviceNameContent(
    deviceName: String,
    onDeviceNameChange: (String) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(
            "Name this phone",
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold,
        )
        Text(
            "This name appears on your Mac so you can easily tell multiple phones apart.",
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        OutlinedTextField(
            value = deviceName,
            onValueChange = { if (it.length <= 40) onDeviceNameChange(it) },
            label = { Text("Phone name") },
            supportingText = { Text("${deviceName.length}/40 characters · e.g. Work Pixel or Personal Phone") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedCard(Modifier.fillMaxWidth()) {
            ListItem(
                headlineContent = { Text("Role: Android phone") },
                supportingContent = { Text("Pairs with one or more LinkToMac desktops.") },
                leadingContent = { Icon(painterResource(R.drawable.ic_link), contentDescription = null) },
            )
        }
    }
}

@Composable
private fun OnboardingPermissionsContent(
    permissions: Map<PermissionKey, Boolean>,
    postNotificationsGranted: Boolean,
    allFilesGranted: Boolean,
    onRequestPostNotifications: () -> Unit,
    onTapPermission: (PermissionKey) -> Unit,
    onTapAllFiles: () -> Unit,
    onOpenAppInfo: () -> Unit,
) {
    val oem = remember { SettingsIntents.currentOem() }
    val keys = remember { OnboardingStateMachine.permissionOrderForFlavor(BuildConfig.IS_FULL_FLAVOR) }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(
            "Set up permissions",
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold,
        )
        Text(
            if (BuildConfig.IS_FULL_FLAVOR)
                "Enable only what you need. Sensitive permissions show a clear explanation before opening Android Settings."
            else
                "This companion build keeps Play Protect-friendly permissions only. Install the full build via USB if you want remote touch control, notification mirror, or SMS.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            OutlinedCard(Modifier.fillMaxWidth()) {
                ListItem(
                    headlineContent = { Text("App notifications", fontWeight = FontWeight.Medium) },
                    supportingContent = { Text("Shows live connection status while linked to your Mac.") },
                    leadingContent = { Icon(painterResource(R.drawable.ic_bell), contentDescription = null) },
                    trailingContent = {
                        TextButton(onClick = onRequestPostNotifications) {
                            if (postNotificationsGranted) {
                                Icon(
                                    painterResource(R.drawable.ic_check),
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.tertiary,
                                    modifier = Modifier.size(18.dp),
                                )
                                Spacer(Modifier.width(4.dp))
                                Text("Allowed", color = MaterialTheme.colorScheme.tertiary)
                            } else {
                                Text("Allow")
                            }
                        }
                    },
                )
            }
        }

        if (BuildConfig.IS_FULL_FLAVOR && Build.VERSION.SDK_INT >= 33 &&
            (permissions[PermissionKey.ACCESSIBILITY] != true || permissions[PermissionKey.NOTIFICATIONS_ACCESS] != true)
        ) {
            Surface(
                color = MaterialTheme.colorScheme.surfaceVariant,
                shape = MaterialTheme.shapes.medium,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text("If a toggle is grayed out (Android 13+):", style = MaterialTheme.typography.labelLarge)
                    SettingsIntents.RESTRICTED_GUIDANCE_STEPS.forEachIndexed { idx, step ->
                        Text("${idx + 1}. $step", style = MaterialTheme.typography.bodySmall)
                    }
                    TextButton(onClick = onOpenAppInfo, contentPadding = PaddingValues(0.dp)) {
                        Text("Open App info")
                    }
                }
            }
        }

        keys.forEach { key ->
            val granted = permissions[key] == true
            val copy = SettingsIntents.stepCopy(key, oem, Build.VERSION.SDK_INT)
            val optional = key in SettingsIntents.OPTIONAL_KEYS
            OutlinedCard(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                when (key) {
                                    PermissionKey.NOTIFICATIONS_ACCESS -> "Notification access"
                                    PermissionKey.ACCESSIBILITY -> "Remote control"
                                    PermissionKey.BATTERY -> "Background connection"
                                    PermissionKey.CAMERA_MIC -> "Camera and microphone"
                                    PermissionKey.COMMS_SMS_PHONE -> "Calls, messages, and contacts"
                                    PermissionKey.FILES -> "Files and photos"
                                },
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                if (optional) "Optional" else "Recommended",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        TextButton(onClick = { onTapPermission(key) }) {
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
                    }
                    Text(copy.why, style = MaterialTheme.typography.bodySmall)
                    if (!granted) {
                        Text(
                            copy.instruction,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }

        if (BuildConfig.ENABLE_ALL_FILES && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            OutlinedCard(Modifier.fillMaxWidth()) {
                ListItem(
                    headlineContent = {
                        Column {
                            Text("All files access", fontWeight = FontWeight.SemiBold)
                            Text("Optional", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    },
                    supportingContent = { Text("Browse Quick Share downloads, PDFs, ZIPs, and other folders from your Mac.") },
                    leadingContent = { Icon(painterResource(R.drawable.ic_folder), contentDescription = null) },
                    trailingContent = {
                        TextButton(onClick = onTapAllFiles) {
                            Text(if (allFilesGranted) "Manage" else "Set up")
                        }
                    },
                )
            }
        }
    }
}

@Composable
private fun OnboardingPairingContent(
    connected: Boolean,
    connectedMacName: String,
    discoveredHost: String,
    discoveredPort: Int,
    discoveredName: String,
    onScanQr: () -> Unit,
    onConnectDiscovered: (String, Int, String) -> Unit,
    onConnectUsb: () -> Unit,
    onConnectManual: (String) -> Boolean,
) {
    var usbReady by remember { mutableStateOf(false) }
    var connectingTarget by remember { mutableStateOf("") }
    var showManual by remember { mutableStateOf(false) }
    var manualAddress by remember { mutableStateOf("") }
    var manualError by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        usbReady = withContext(Dispatchers.IO) {
            try {
                Socket().use { it.connect(InetSocketAddress("127.0.0.1", 54921), 600) }
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(
            if (connected) "Connected to $connectedMacName" else "Pair with your Mac",
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold,
        )
        Text(
            if (connected) "You're linked and ready to continue."
            else "Open LinkToMac on your Mac and scan its QR code, pick a nearby Mac, or connect with USB.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        if (connected) {
            ElevatedCard(
                Modifier.fillMaxWidth(),
                colors = CardDefaults.elevatedCardColors(containerColor = MaterialTheme.colorScheme.tertiaryContainer),
            ) {
                Row(
                    modifier = Modifier.padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Icon(
                        painterResource(R.drawable.ic_check),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onTertiaryContainer,
                    )
                    Text(
                        "Connected to ${connectedMacName.ifBlank { "your Mac" }}",
                        color = MaterialTheme.colorScheme.onTertiaryContainer,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }

        Button(onClick = onScanQr, modifier = Modifier.fillMaxWidth()) {
            Icon(painterResource(R.drawable.ic_qr), contentDescription = null)
            Spacer(Modifier.width(8.dp))
            Text("Scan QR code on Mac")
        }

        if (discoveredHost.isNotBlank()) {
            val cleanName = discoveredName.removePrefix("LinkToMac-").ifBlank { discoveredHost }
            OutlinedCard(
                onClick = {
                    connectingTarget = cleanName
                    onConnectDiscovered(discoveredHost, discoveredPort, discoveredName)
                },
                modifier = Modifier.fillMaxWidth(),
            ) {
                ListItem(
                    headlineContent = { Text(if (connectingTarget == cleanName && !connected) "Connecting to $cleanName…" else "Connect to nearby Mac") },
                    supportingContent = {
                        Text(
                            if (connectingTarget == cleanName && !connected) "Waiting for your Mac (same Google account required)…"
                            else cleanName
                        )
                    },
                    leadingContent = {
                        if (connectingTarget == cleanName && !connected) {
                            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        } else {
                            Icon(painterResource(R.drawable.ic_wifi), contentDescription = null)
                        }
                    },
                )
            }
        }

        OutlinedCard(
            onClick = onConnectUsb,
            enabled = usbReady,
            modifier = Modifier.fillMaxWidth(),
        ) {
            ListItem(
                headlineContent = { Text("Connect over USB") },
                supportingContent = {
                    Text(if (usbReady) "Cable bridge detected and ready" else "Plug in USB with USB debugging enabled")
                },
                leadingContent = { Icon(painterResource(R.drawable.ic_usb), contentDescription = null) },
            )
        }

        TextButton(onClick = { showManual = !showManual }) {
            Text(if (showManual) "Hide manual address" else "Enter address manually")
        }
        if (showManual) {
            OutlinedTextField(
                value = manualAddress,
                onValueChange = {
                    manualAddress = it
                    manualError = false
                },
                label = { Text("Mac IP, host, or relay address") },
                isError = manualError,
                supportingText = if (manualError) {
                    { Text("Enter a valid host or IP address") }
                } else null,
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedButton(
                onClick = { manualError = !onConnectManual(manualAddress.trim()) },
                enabled = manualAddress.isNotBlank(),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text("Connect")
            }
        }
    }
}

@Composable
private fun OnboardingReadyContent(
    accountEmail: String?,
    deviceName: String,
    connected: Boolean,
    connectedMacName: String,
    permissions: Map<PermissionKey, Boolean>,
    postNotificationsGranted: Boolean,
    onFixPermissions: () -> Unit,
) {
    val keys = remember { OnboardingStateMachine.permissionOrderForFlavor(BuildConfig.IS_FULL_FLAVOR) }
    val grantedCount = keys.count { permissions[it] == true } + if (postNotificationsGranted) 1 else 0
    val totalCount = keys.size + 1

    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(
            "You're all set",
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.Bold,
        )
        Text(
            "Everything is configured for this device. You can update settings, send feedback, or re-run setup anytime.",
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Card(Modifier.fillMaxWidth()) {
            ListItem(
                headlineContent = { Text("Account") },
                supportingContent = { Text(accountEmail ?: "Signed in") },
                leadingContent = { Icon(painterResource(R.drawable.ic_check), contentDescription = null, tint = MaterialTheme.colorScheme.tertiary) },
            )
            HorizontalDivider(Modifier.padding(horizontal = 16.dp))
            ListItem(
                headlineContent = { Text("Phone name") },
                supportingContent = { Text(deviceName) },
                leadingContent = { Icon(painterResource(R.drawable.ic_link), contentDescription = null) },
            )
            HorizontalDivider(Modifier.padding(horizontal = 16.dp))
            ListItem(
                headlineContent = { Text("Mac connection") },
                supportingContent = { Text(if (connected) "Connected to $connectedMacName" else "Not paired yet — pair from Home anytime") },
                leadingContent = { Icon(painterResource(R.drawable.ic_wifi), contentDescription = null) },
            )
            HorizontalDivider(Modifier.padding(horizontal = 16.dp))
            ListItem(
                headlineContent = { Text("Permissions") },
                supportingContent = { Text("$grantedCount of $totalCount enabled") },
                leadingContent = { Icon(painterResource(R.drawable.ic_settings), contentDescription = null) },
                trailingContent = {
                    if (grantedCount < totalCount) {
                        TextButton(onClick = onFixPermissions) { Text("Review") }
                    }
                },
            )
        }
        Text(
            "Build: ${BuildConfig.FLAVOR_LABEL} · v${BuildConfig.VERSION_NAME}",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
fun FeedbackDialog(
    busy: Boolean,
    error: String,
    onDismiss: () -> Unit,
    onSubmit: (rating: Int, category: String, message: String) -> Unit,
) {
    var rating by remember { mutableIntStateOf(5) }
    var category by remember { mutableStateOf("review") }
    var message by remember { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Send review or feedback") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Rating", style = MaterialTheme.typography.labelLarge)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    (1..5).forEach { star ->
                        FilterChip(
                            selected = rating == star,
                            onClick = { rating = star },
                            label = { Text("$star★") },
                        )
                    }
                }
                Text("Type", style = MaterialTheme.typography.labelLarge)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf("review" to "Review", "bug" to "Bug", "feature" to "Idea").forEach { (id, label) ->
                        FilterChip(
                            selected = category == id,
                            onClick = { category = id },
                            label = { Text(label) },
                        )
                    }
                }
                OutlinedTextField(
                    value = message,
                    onValueChange = { if (it.length <= 2000) message = it },
                    label = { Text("Tell us what worked or what broke") },
                    minLines = 3,
                    maxLines = 5,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (error.isNotBlank()) {
                    Text(error, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            Button(
                onClick = { onSubmit(rating, category, message) },
                enabled = !busy,
            ) {
                Text(if (busy) "Sending…" else "Submit")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) { Text("Cancel") }
        },
    )
}

@Composable
fun DeleteAccountDialog(
    busy: Boolean,
    error: String,
    onDismiss: () -> Unit,
    onConfirm: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Delete account?") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("This permanently deletes your LinkToMac profile, linked device records, usage stats, and login. You'll need to sign in again to use the app.")
                if (error.isNotBlank()) {
                    Text(error, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            Button(
                onClick = onConfirm,
                enabled = !busy,
                colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
            ) {
                Text(if (busy) "Deleting…" else "Delete account")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) { Text("Cancel") }
        },
    )
}
