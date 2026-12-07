package com.example.chart

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * Home-screen widget: shows the latest analysis (pair + sentiment), the
 * credits left and the open-streak. The Flutter side writes the values with
 * the home_widget plugin (see lib/services/home_widget_service.dart).
 */
class ChartWidgetProvider : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        appWidgetIds.forEach { widgetId ->
            val views = RemoteViews(context.packageName, R.layout.chart_widget).apply {
                val pendingIntent = HomeWidgetLaunchIntent.getActivity(
                    context,
                    MainActivity::class.java
                )
                setOnClickPendingIntent(R.id.widget_root, pendingIntent)

                setTextViewText(
                    R.id.widget_title,
                    widgetData.getString("widget_title", "No analysis yet")
                )
                setTextViewText(
                    R.id.widget_sentiment,
                    widgetData.getString("widget_sentiment", "Tap to analyse a chart")
                )
                setTextViewText(
                    R.id.widget_footer,
                    widgetData.getString("widget_footer", "")
                )
            }
            appWidgetManager.updateAppWidget(widgetId, views)
        }
    }
}
