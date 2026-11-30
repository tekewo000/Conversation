package jp.tekewo.conversation

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal val conversationColors = darkColorScheme(
    background = Color(0xFF101821),
    onBackground = Color(0xFFF4F1EB),
    surface = Color(0xFF1D2B35),
    onSurface = Color(0xFFF4F1EB),
    surfaceVariant = Color(0xFF30414B),
    onSurfaceVariant = Color(0xFFC4CFD3),
    surfaceContainerLow = Color(0xFF17232C),
    surfaceContainer = Color(0xFF1D2B35),
    surfaceContainerHigh = Color(0xFF263641),
    surfaceContainerHighest = Color(0xFF30414B),
    primary = Color(0xFFF4CE91),
    onPrimary = Color(0xFF2B1D0D),
    primaryContainer = Color(0xFF453622),
    onPrimaryContainer = Color(0xFFFFDEA9),
    secondaryContainer = Color(0xFF30414B),
    onSecondaryContainer = Color(0xFFF4F1EB),
    outline = Color(0xFF83959E),
    outlineVariant = Color(0xFF364A56),
    error = Color(0xFFFFB4AB),
    onError = Color(0xFF561E1C),
    errorContainer = Color(0xFF442729),
    onErrorContainer = Color(0xFFFFDAD5),
)

private val defaultTypography = Typography()
internal val conversationTypography = Typography(
    titleLarge = defaultTypography.titleLarge.copy(lineHeight = 28.sp, letterSpacing = 0.sp),
    titleMedium = defaultTypography.titleMedium.copy(letterSpacing = 0.sp),
    titleSmall = defaultTypography.titleSmall.copy(letterSpacing = 0.sp),
    bodyLarge = defaultTypography.bodyLarge.copy(lineHeight = 25.sp, letterSpacing = 0.sp),
    bodyMedium = defaultTypography.bodyMedium.copy(lineHeight = 22.sp, letterSpacing = 0.sp),
    labelLarge = defaultTypography.labelLarge.copy(letterSpacing = 0.sp),
    labelMedium = defaultTypography.labelMedium.copy(letterSpacing = 0.sp),
)

private val assistantBubble = Color(0xFF493746)
private val userBubble = Color(0xFF2A4142)
private val assistantBubbleShape = RoundedCornerShape(6.dp, 18.dp, 18.dp, 18.dp)
private val userBubbleShape = RoundedCornerShape(18.dp, 6.dp, 18.dp, 18.dp)

internal fun Modifier.messageBubble(user: Boolean) =
    background(if (user) userBubble else assistantBubble, if (user) userBubbleShape else assistantBubbleShape)
        .padding(horizontal = 14.dp, vertical = 10.dp)
