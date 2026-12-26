package jp.tekewo.conversation

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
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

private val japaneseFont = FontFamily(Font(R.font.noto_sans_jp_regular))
private val japanese = LocaleList("ja-JP")
private val messageLineBreak = LineBreak.Simple.copy(strictness = LineBreak.Strictness.Strict)

internal fun chatTextStyle(textSize: Int) = TextStyle(
    fontFamily = japaneseFont, localeList = japanese, color = Color(0xFFFAF8F3),
    fontSize = textSize.sp, lineHeight = (textSize * 1.6f).sp, letterSpacing = 0.sp,
    textAlign = TextAlign.Start, lineBreak = messageLineBreak
)

private val defaultTypography = Typography()
private fun TextStyle.japaneseUi() = copy(fontFamily = japaneseFont, localeList = japanese, letterSpacing = 0.sp)

internal val conversationTypography = Typography(
    titleLarge = defaultTypography.titleLarge.japaneseUi().copy(lineHeight = 30.sp),
    titleMedium = defaultTypography.titleMedium.japaneseUi(),
    titleSmall = defaultTypography.titleSmall.japaneseUi(),
    bodyLarge = defaultTypography.bodyLarge.japaneseUi().copy(lineHeight = 26.sp),
    bodyMedium = defaultTypography.bodyMedium.japaneseUi().copy(fontSize = 15.sp, lineHeight = 23.sp),
    bodySmall = defaultTypography.bodySmall.japaneseUi().copy(fontSize = 13.sp, lineHeight = 20.sp),
    labelLarge = defaultTypography.labelLarge.japaneseUi(),
    labelMedium = defaultTypography.labelMedium.japaneseUi().copy(fontSize = 13.sp, lineHeight = 20.sp),
    labelSmall = defaultTypography.labelSmall.japaneseUi().copy(fontSize = 13.sp, lineHeight = 19.sp),
)

private val assistantBubble = Color(0xFF24343F)
private val userBubble = Color(0xFF23504E)
private val assistantBubbleShape = RoundedCornerShape(6.dp, 18.dp, 18.dp, 18.dp)
private val userBubbleShape = RoundedCornerShape(18.dp, 6.dp, 18.dp, 18.dp)

internal fun Modifier.messageBubble(user: Boolean) =
    background(if (user) userBubble else assistantBubble, if (user) userBubbleShape else assistantBubbleShape)
        .padding(horizontal = 14.dp, vertical = 10.dp)
