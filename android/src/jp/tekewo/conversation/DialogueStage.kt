package jp.tekewo.conversation

import android.graphics.Bitmap
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.PI
import kotlin.math.sin

private val amber = Color(0xffffd8a6)

internal fun Modifier.dialogueBackground() = drawWithCache {
    val base = Brush.verticalGradient(listOf(Color(0xff313535), Color(0xff193838), Color(0xff0c2023)))
    val glow = Brush.radialGradient(listOf(Color(0x905e402a), Color.Transparent),
        center = Offset(size.width * .64f, size.height * .19f), radius = size.maxDimension * .62f)
    onDrawBehind { drawRect(base); drawRect(glow) }
}

internal fun dialogueTextStyle(size: Int) = TextStyle(
    fontFamily = FontFamily.Serif, color = Color(0xfffff5e6), textAlign = TextAlign.Center,
    fontSize = (size + 4).sp, lineHeight = ((size + 4) * 1.65f).sp, letterSpacing = .3.sp
)

@Composable
internal fun DialogueStage(
    name: String, portrait: Bitmap?, profile: Runnable?, pending: Boolean, turn: Long?,
    emotion: String, onHistory: () -> Unit, content: @Composable ColumnScope.() -> Unit
) {
    val scroll = rememberScrollState()
    LaunchedEffect(turn) { scroll.scrollTo(0) }
    // Read the animation only during drawing. No timer runs when the reply is complete.
    val phase = if (pending) rememberInfiniteTransition(label = "reply").animateFloat(
        0f, (2 * PI).toFloat(), infiniteRepeatable(tween(1500, easing = LinearEasing)), label = "pulse")
    else null
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val diameter = minOf(maxWidth * .91f, maxHeight * .56f, 396.dp)
        val compact = maxHeight < 260.dp
        Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(bottom = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (!compact) {
                Spacer(Modifier.height((this@BoxWithConstraints.maxHeight * .045f).coerceAtMost(40.dp)))
                Box(Modifier.size(diameter)
                    .pointerInput(Unit) {
                        var distance = 0f
                        detectVerticalDragGestures(onDragStart = { distance = 0f },
                            onDragEnd = { if (distance < -55.dp.toPx()) onHistory() }
                        ) { _, delta -> distance += delta }
                    }, contentAlignment = Alignment.Center) {
                    Canvas(Modifier.matchParentSize()) {
                        val r = size.minDimension / 2
                        val pulse = phase?.let { .5f + .5f * sin(it.value) } ?: 0f
                        drawCircle(Brush.radialGradient(
                            listOf(Color.Transparent, amber.copy(alpha = .11f + .11f * pulse), Color.Transparent),
                            radius = r * 1.1f), r * 1.1f)
                        drawCircle(amber.copy(alpha = .20f), r * (.98f + .02f * pulse), style = Stroke(1.dp.toPx()))
                        drawCircle(amber.copy(alpha = .36f), r * (.91f + .03f * pulse), style = Stroke(1.dp.toPx()))
                        drawCircle(amber.copy(alpha = .72f), r * .845f, style = Stroke(1.5.dp.toPx()))
                    }
                    Box(Modifier.fillMaxSize(.84f).clip(CircleShape)
                        .background(Brush.linearGradient(listOf(Color(0xff51716a), Color(0xff203d3c))))
                        .then(if (name.isBlank()) Modifier else Modifier
                            .clickable(enabled = profile != null, role = Role.Button) { profile?.run() }
                            .semantics { contentDescription = "${name}のプロフィールを見る" }),
                        contentAlignment = Alignment.Center) {
                        when {
                            portrait != null -> Image(remember(portrait) { portrait.asImageBitmap() }, null,
                                Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                            name.isNotBlank() -> Text(name.substring(0, name.offsetByCodePoints(0, 1)),
                                Modifier.clearAndSetSemantics { }, fontFamily = FontFamily.Serif,
                                fontSize = (diameter.value * .28f).sp, color = amber)
                            else -> Icon(ConversationIcons.Person, null, Modifier.fillMaxSize(.4f), tint = amber)
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
                Canvas(Modifier.width(diameter * .68f).height(34.dp)) {
                    val time = phase?.value ?: 0f
                    for (i in 0..32) {
                        val envelope = sin(PI * i / 32).toFloat()
                        val wave = if (phase == null) .12f else .26f + .74f * sin(i * 2.1f + time * 2).let { it * it }
                        val h = envelope * wave * size.height * .42f
                        val x = i * size.width / 32
                        drawLine(amber.copy(alpha = .38f + envelope * .62f),
                            Offset(x, center.y - h), Offset(x, center.y + h), 2.6.dp.toPx(), StrokeCap.Round)
                    }
                }
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 12.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (emotion.isNotBlank()) Text(emotion, color = amber, fontSize = 14.sp, textAlign = TextAlign.Center)
                content()
            }
        }
    }
}
