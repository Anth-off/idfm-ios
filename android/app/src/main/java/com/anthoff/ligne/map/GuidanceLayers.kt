@file:OptIn(com.mapbox.maps.MapboxExperimental::class)

package com.anthoff.ligne.map

import androidx.core.graphics.createBitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import androidx.compose.ui.graphics.toArgb
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.core.TransitMode
import com.anthoff.ligne.core.cssColorOf
import com.anthoff.ligne.ui.hex
import com.anthoff.ligne.ui.t
import com.mapbox.geojson.Feature
import com.mapbox.geojson.FeatureCollection
import com.mapbox.geojson.Point
import com.mapbox.maps.Style
import com.mapbox.maps.extension.style.expressions.generated.Expression
import com.mapbox.maps.extension.style.image.addImage
import com.mapbox.maps.extension.style.image.image
import com.mapbox.maps.extension.style.layers.addLayer
import com.mapbox.maps.extension.style.layers.generated.circleLayer
import com.mapbox.maps.extension.style.layers.generated.lineLayer
import com.mapbox.maps.extension.style.layers.generated.symbolLayer
import com.mapbox.maps.extension.style.layers.properties.generated.CirclePitchAlignment
import com.mapbox.maps.extension.style.layers.properties.generated.IconAnchor
import com.mapbox.maps.extension.style.layers.properties.generated.LineCap
import com.mapbox.maps.extension.style.layers.properties.generated.LineJoin
import com.mapbox.maps.extension.style.layers.properties.generated.TextAnchor
import com.mapbox.maps.extension.style.sources.addSource
import com.mapbox.maps.extension.style.sources.generated.geoJsonSource
import kotlin.math.ceil

/** Tracé de guidage comme sur iPhone. La lumière nocturne ne doit pas assombrir le trajet. */
internal fun Style.addGuidancePath(source: String, color: Int, walk: Boolean) {
    fun width(low: Double, medium: Double, high: Double) = Expression.interpolate {
        linear()
        zoom()
        stop { literal(12.0); literal(low) }
        stop { literal(16.0); literal(medium) }
        stop { literal(18.0); literal(high) }
    }
    if (!walk) addLayer(lineLayer("halo-$source", source) {
        slot("middle")
        lineColor(color)
        lineWidth(width(8.0, 16.0, 24.0))
        lineOpacity(0.24)
        lineCap(LineCap.ROUND)
        lineJoin(LineJoin.ROUND)
        lineEmissiveStrength(1.0)
        lineOcclusionOpacity(0.2)
    })
    addLayer(lineLayer("voie-$source", source) {
        slot("middle")
        if (walk) {
            lineColor("#73ADFF")
            lineDasharray(listOf(0.0, 2.0))
            lineWidth(width(4.0, 7.0, 10.0))
        } else {
            lineColor(color)
            lineWidth(width(3.5, 6.5, 10.0))
        }
        lineCap(LineCap.ROUND)
        lineJoin(LineJoin.ROUND)
        lineEmissiveStrength(1.0)
        lineOcclusionOpacity(0.5)
    })
}

/** Nommer la montée et la descente. Garder les arrêts intermédiaires plus discrets. */
internal fun Style.addGuidanceStops(journey: Journey) {
    val features = journey.transitLegs.flatMap { leg ->
        val color = cssColorOf(leg.line?.colorHex.orEmpty())
        fun stop(point: Point, name: String?): Feature = Feature.fromGeometry(point).apply {
            addStringProperty("color", color)
            addNumberProperty("rayon", if (name == null) 4 else 7)
            addNumberProperty("trait", if (name == null) 1.5 else 3.0)
            if (!name.isNullOrBlank()) addStringProperty("nom", name)
        }
        if (leg.stops.isEmpty()) listOfNotNull(leg.from, leg.to).mapNotNull { place ->
            place.coordinate?.let { stop(Point.fromLngLat(it.longitude, it.latitude), place.name) }
        } else leg.stops.mapIndexedNotNull { i, station ->
            station.coordinate?.let {
                stop(Point.fromLngLat(it.longitude, it.latitude), station.name.takeIf { i == 0 || i == leg.stops.lastIndex })
            }
        }
    }
    addSource(geoJsonSource("arrets") { featureCollection(FeatureCollection.fromFeatures(features)) })
    addLayer(circleLayer("stations", "arrets") {
        circleRadius(Expression.get("rayon"))
        circleColor("#FFFFFF")
        circleStrokeColor(Expression.toColor(Expression.get("color")))
        circleStrokeWidth(Expression.get("trait"))
        circleSortKey(Expression.get("rayon"))
        circlePitchAlignment(CirclePitchAlignment.MAP)
        circleEmissiveStrength(1.0)
    })
    addLayer(symbolLayer("noms-arrets", "arrets") {
        filter(Expression.has("nom"))
        textField(Expression.get("nom"))
        textSize(12.5)
        textColor("#F2F4F7")
        textHaloColor("#10131B")
        textHaloWidth(1.6)
        textAnchor(TextAnchor.TOP)
        textOffset(listOf(0.0, 0.9))
        textEmissiveStrength(1.0)
        textOcclusionOpacity(1.0)
    })
}

internal fun Style.addVehicleHalo() {
    addLayer(circleLayer("halo-rame", "position") {
        filter(Expression.has("modele"))
        slot("middle")
        circleColor(Expression.toColor(Expression.get("color")))
        circleRadius(Expression.get("halo"))
        circleOpacity(0.25)
        circleStrokeWidth(2.0)
        circleStrokeColor("#FFFFFF")
        circleStrokeOpacity(0.85)
        circlePitchAlignment(CirclePitchAlignment.MAP)
        circleEmissiveStrength(1.0)
    })
}

internal fun Style.addVehicleBadge() {
    addLayer(symbolLayer("pastille-rame", "position") {
        filter(Expression.has("pastille"))
        iconImage(Expression.get("pastille"))
        iconAnchor(IconAnchor.BOTTOM)
        iconOffset(listOf(0.0, -18.0))
        iconAllowOverlap(true)
        iconIgnorePlacement(true)
        iconEmissiveStrength(1.0)
        iconOcclusionOpacity(1.0)
    })
}

/** Une seule image par ligne dans le style, même si la position change plusieurs fois par seconde. */
internal fun Style.badgeFor(line: LineInfo): String {
    val code = line.code.take(12)
    val key = "guidage-${line.mode}-$code-${line.colorHex}-${line.textColorHex}"
    if (hasStyleImage(key)) return key
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create("sans-serif-condensed", Typeface.BOLD)
        textSize = if (code.length > 2) 10f else 12f
        textAlign = Paint.Align.CENTER
        color = hex(line.colorHex).toArgb()
    }
    val width = maxOf(22, ceil(paint.measureText(code)).toInt() + 10)
    val radius = if (line.mode == TransitMode.metro) 11f else 6f
    val bitmap = createBitmap((width + 4) * 3, 78)
    Canvas(bitmap).apply {
        scale(3f, 3f)
        drawRoundRect(2f, 2f, width + 2f, 24f, radius, radius, paint)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = 1.5f
        paint.color = 0xB3000000.toInt()
        drawRoundRect(2f, 2f, width + 2f, 24f, radius, radius, paint)
        paint.style = Paint.Style.FILL
        paint.color = hex(line.textColorHex).toArgb()
        drawText(code, width / 2f + 2f, 13f - (paint.ascent() + paint.descent()) / 2f, paint)
    }
    addImage(image(key, bitmap) { scale(3f) })
    return key
}

/** Le point du quai est distinct de la position du voyageur, même quand les deux se superposent. */
internal fun Style.addBoardingMarker() {
    addSource(geoJsonSource("quai") { featureCollection(FeatureCollection.fromFeatures(emptyList())) })
    addLayer(circleLayer("depart-quai", "quai") {
        circleRadius(5.5)
        circleColor("#FFFFFF")
        circleStrokeWidth(3.0)
        circleStrokeColor(Expression.toColor(Expression.get("color")))
        circleEmissiveStrength(1.0)
    })
    addLayer(symbolLayer("nom-quai", "quai") {
        iconImage(Expression.get("badge"))
        iconAnchor(IconAnchor.BOTTOM)
        iconOffset(listOf(0.0, -9.0))
        iconAllowOverlap(true)
        iconIgnorePlacement(true)
        iconEmissiveStrength(1.0)
        iconOcclusionOpacity(1.0)
    })
}

internal fun Style.boardingBadge(line: LineInfo): String {
    val label = t(if (line.mode.sharesTheRoad) "Arrêt" else "Quai")
    val key = "quai-${line.colorHex}-${line.textColorHex}-$label"
    if (hasStyleImage(key)) return key
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create("sans-serif", Typeface.BOLD)
        textSize = 12f
    }
    val width = ceil(paint.measureText(label)).toInt() + 34
    val bitmap = createBitmap(width * 3, 84)
    Canvas(bitmap).apply {
        scale(3f, 3f)
        paint.color = 0xD0000000.toInt()
        drawRoundRect(0f, 1f, width.toFloat(), 27f, 13f, 13f, paint)
        paint.color = hex(line.colorHex).toArgb()
        drawRoundRect(1.5f, 2.5f, width - 1.5f, 25.5f, 12f, 12f, paint)
        paint.color = hex(line.textColorHex).toArgb()
        drawText(label, 24f, 14f - (paint.ascent() + paint.descent()) / 2f, paint)
        drawRoundRect(8f, 7f, 19f, 19f, 3f, 3f, paint)
        drawLine(11f, 18f, 9f, 21f, paint)
        drawLine(16f, 18f, 18f, 21f, paint)
        paint.color = hex(line.colorHex).toArgb()
        drawRoundRect(9.5f, 9f, 17.5f, 14f, 1f, 1f, paint)
        drawCircle(11f, 16.5f, 1f, paint)
        drawCircle(16f, 16.5f, 1f, paint)
    }
    addImage(image(key, bitmap) { scale(3f) })
    return key
}
