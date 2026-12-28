package local.example.raavu

import android.app.Activity
import android.os.Bundle
import android.os.SystemClock
import android.widget.TextView
import local.example.raavu.engine.DayScores
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.NativeEngine
import local.example.raavu.engine.NativeEngineClient
import local.example.raavu.engine.SampleDataSupport
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

/**
 * Part 1 proof-of-concept screen: calls the shared Swift engine through plain JNI,
 * opens a database, and displays Sleep, Readiness, and Activity for one day.
 * No scoring, decoding, or wording logic lives in Kotlin, and no readings are logged.
 */
class MainActivity : Activity() {
    private val engineClient = NativeEngineClient()
    private val executor = Executors.newSingleThreadExecutor()

    val loadLatch = CountDownLatch(1)

    @Volatile
    var lastScores: DayScores? = null
        private set

    @Volatile
    var lastError: EngineError? = null
        private set

    @Volatile
    var loadDurationMs: Long = -1L
        private set

    private lateinit var dayLabel: TextView
    private lateinit var statusLabel: TextView
    private lateinit var sleepScore: TextView
    private lateinit var sleepInsight: TextView
    private lateinit var readinessScore: TextView
    private lateinit var readinessInsight: TextView
    private lateinit var activityScore: TextView
    private lateinit var activityInsight: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        dayLabel = findViewById(R.id.day_label)
        statusLabel = findViewById(R.id.engine_status)
        sleepScore = findViewById(R.id.sleep_score)
        sleepInsight = findViewById(R.id.sleep_insight)
        readinessScore = findViewById(R.id.readiness_score)
        readinessInsight = findViewById(R.id.readiness_insight)
        activityScore = findViewById(R.id.activity_score)
        activityInsight = findViewById(R.id.activity_insight)

        val startMs = SystemClock.elapsedRealtime()
        val appCacheDir = cacheDir
        executor.execute {
            val result = loadScoresAfterConfiguringTempDir(
                configureTempDir = { NativeEngine.configureTempDirectory(appCacheDir, overwrite = true) },
                loadScores = {
                    when (val launchDb = SampleDataSupport.prepareLaunchDatabase(applicationContext, engineClient)) {
                        is EngineResult.Success -> engineClient.dayScores(
                            launchDb.data.path,
                            launchDb.data.dayIso,
                            TimeZone.getDefault().id
                        )
                        is EngineResult.Failure -> launchDb
                    }
                }
            )
            val elapsedMs = SystemClock.elapsedRealtime() - startMs

            runOnUiThread {
                loadDurationMs = elapsedMs
                if (!isFinishing && !isDestroyed) {
                    renderResult(result)
                }
                loadLatch.countDown()
            }
        }
    }

    override fun onDestroy() {
        executor.shutdownNow()
        super.onDestroy()
    }

    internal companion object {
        fun loadScoresAfterConfiguringTempDir(
            configureTempDir: () -> EngineError?,
            loadScores: () -> EngineResult<DayScores>
        ): EngineResult<DayScores> {
            val tempDirError = configureTempDir()
            if (tempDirError != null) {
                return EngineResult.Failure(tempDirError)
            }
            return loadScores()
        }
    }

    private fun renderResult(result: EngineResult<DayScores>) {
        when (result) {
            is EngineResult.Success -> {
                val scores = result.data
                lastScores = scores
                lastError = null
                dayLabel.text = scores.day
                sleepScore.text = formatScore(scores.sleep)
                sleepInsight.text = scores.sleepInsight
                readinessScore.text = formatScore(scores.readiness)
                readinessInsight.text = scores.readinessInsight
                activityScore.text = formatScore(scores.activity)
                activityInsight.text = scores.activityInsight
                statusLabel.text = if (scores.hasData) {
                    "SQLite ${scores.sqliteVersion}"
                } else {
                    getString(R.string.status_no_data)
                }
            }
            is EngineResult.Failure -> {
                lastScores = null
                lastError = result.error
                statusLabel.text = "${result.error.code}: ${result.error.message}"
            }
        }
    }

    private fun formatScore(score: Int?): String =
        score?.toString() ?: getString(R.string.score_placeholder)
}
