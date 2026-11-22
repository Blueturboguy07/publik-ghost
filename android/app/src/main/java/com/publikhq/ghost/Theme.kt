package com.publikhq.ghost

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

/** The colors of the iPhone app: Apple system colors, blue #087BFF, green #2DAF50. */
data class Palette(
    val dark: Boolean,
    val material: Color,
    /** The tint of the glass panels over the blurred map. */
    val glass: Color,
    val primary: Color,
    val secondary: Color,
    val tertiary: Color,
    val fill: Color,
    val separator: Color,
    /** The setup screen. */
    val background: Color,
    /** The Settings drawing on the setup screen. */
    val card: Color,
    /** The rows in the Settings drawing. */
    val rows: Color,
) {
    val blue = Color(0xFF087BFF)
    val green = Color(0xFF2DAF50)
    val shadow = Color.Black.copy(alpha = 0.22f)
}

private val Light = Palette(
    dark = false,
    material = Color.White.copy(alpha = 0.95f),
    glass = Color(0xFFF7F7F9).copy(alpha = 0.72f),
    primary = Color.Black,
    secondary = Color(0x993C3C43),
    tertiary = Color(0x4D3C3C43),
    fill = Color(0x2E3C3C43),
    separator = Color(0x4A3C3C43),
    background = Color(0xFFF2F2F7),
    card = Color.White,
    rows = Color(0xFFF2F2F7),
)

private val Dark = Palette(
    dark = true,
    material = Color(0xFF1C1C1E).copy(alpha = 0.94f),
    glass = Color(0xFF252528).copy(alpha = 0.70f),
    primary = Color.White,
    secondary = Color(0x99EBEBF5),
    tertiary = Color(0x4DEBEBF5),
    fill = Color(0x52787880),
    separator = Color(0x99545458),
    background = Color.Black,
    card = Color(0xFF1C1C1E),
    rows = Color(0xFF2C2C2E),
)

val LocalPalette = staticCompositionLocalOf { Light }

object Shapes {
    val card = RoundedCornerShape(24.dp)
    val button = RoundedCornerShape(16.dp)
}

@Composable
fun GhostTheme(content: @Composable () -> Unit) {
    val palette = if (isSystemInDarkTheme()) Dark else Light
    val scheme = if (palette.dark) darkColorScheme(primary = palette.blue) else lightColorScheme(primary = palette.blue)
    MaterialTheme(colorScheme = scheme) {
        CompositionLocalProvider(LocalPalette provides palette, content = content)
    }
}
