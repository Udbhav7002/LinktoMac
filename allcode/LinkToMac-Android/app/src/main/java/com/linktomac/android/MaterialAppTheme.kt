package com.linktomac.android

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

private val LightColors = lightColorScheme(
    primary = Color(0xFF175CD3),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE3EDFF),
    onPrimaryContainer = Color(0xFF123E8A),
    secondary = Color(0xFF475467),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFEAECF0),
    onSecondaryContainer = Color(0xFF344054),
    tertiary = Color(0xFF067647),
    onTertiary = Color.White,
    tertiaryContainer = Color(0xFFD1FADF),
    onTertiaryContainer = Color(0xFF05603A),
    error = Color(0xFFB42318),
    onError = Color.White,
    errorContainer = Color(0xFFFEE4E2),
    onErrorContainer = Color(0xFF912018),
    background = Color(0xFFF8F9FB),
    onBackground = Color(0xFF182230),
    surface = Color.White,
    onSurface = Color(0xFF182230),
    surfaceVariant = Color(0xFFF0F2F5),
    onSurfaceVariant = Color(0xFF475467),
    surfaceContainer = Color.White,
    surfaceContainerHigh = Color(0xFFF7F8FA),
    outline = Color(0xFFCBD1D9),
    outlineVariant = Color(0xFFE4E7EC),
)

private val DarkColors = darkColorScheme(
    primary = Color(0xFFB2CCFF),
    onPrimary = Color(0xFF102F67),
    primaryContainer = Color(0xFF244A91),
    onPrimaryContainer = Color(0xFFE3EDFF),
    secondary = Color(0xFFC0C7D2),
    onSecondary = Color(0xFF29313D),
    secondaryContainer = Color(0xFF3A4350),
    onSecondaryContainer = Color(0xFFE2E7ED),
    tertiary = Color(0xFF75D0A4),
    onTertiary = Color(0xFF053B27),
    tertiaryContainer = Color(0xFF14532D),
    onTertiaryContainer = Color(0xFFD1FADF),
    error = Color(0xFFFFB4AB),
    onError = Color(0xFF690005),
    errorContainer = Color(0xFF93000A),
    onErrorContainer = Color(0xFFFFDAD6),
    background = Color(0xFF101318),
    onBackground = Color(0xFFF0F2F5),
    surface = Color(0xFF171B21),
    onSurface = Color(0xFFF0F2F5),
    surfaceVariant = Color(0xFF252B34),
    onSurfaceVariant = Color(0xFFC0C7D2),
    surfaceContainer = Color(0xFF1B2027),
    surfaceContainerHigh = Color(0xFF222831),
    outline = Color(0xFF66707D),
    outlineVariant = Color(0xFF3A4350),
)

@Composable
fun LinkToMacMaterialTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (isSystemInDarkTheme()) DarkColors else LightColors,
        typography = Typography(),
        shapes = Shapes(
            small = RoundedCornerShape(8.dp),
            medium = RoundedCornerShape(12.dp),
            large = RoundedCornerShape(16.dp),
            extraLarge = RoundedCornerShape(24.dp),
        ),
        content = content,
    )
}
