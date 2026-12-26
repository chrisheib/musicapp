package de.stschiff.musicapp

import android.media.audiofx.DynamicsProcessing
import android.os.Build
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DynamicsCompressor.CHANNEL_NAME
        ).setMethodCallHandler(DynamicsCompressor())
    }
}

private class DynamicsCompressor : MethodChannel.MethodCallHandler {
    private var processing: DynamicsProcessing? = null
    private var audioSessionId: Int? = null
    private var enabled = true
    private var thresholdDb = -26.0
    private var ratio = 4.0
    private var makeupGainDb = 5.0
    private var processingSessionId: Int? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "isSupported" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
                "configure" -> {
                    val arguments = call.arguments as? Map<*, *>
                        ?: throw IllegalArgumentException("Expected configuration map")
                    enabled = arguments.requiredBoolean("enabled")
                    thresholdDb = arguments.requiredDouble("thresholdDb")
                    ratio = arguments.requiredDouble("ratio")
                    makeupGainDb = arguments.requiredDouble("makeupGainDb")
                    audioSessionId = arguments.number("audioSessionId")?.toInt()
                    applyConfiguration()
                    result.success(null)
                }
                "release" -> {
                    releaseProcessing()
                    audioSessionId = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: RuntimeException) {
            releaseProcessing()
            result.error(
                "DYNAMICS_PROCESSING_ERROR",
                error.message ?: "Dynamics processing failed",
                null
            )
        }
    }

    private fun applyConfiguration() {
        val sessionId = audioSessionId
        if (!enabled || sessionId == null || sessionId <= 0 ||
            Build.VERSION.SDK_INT < Build.VERSION_CODES.P
        ) {
            releaseProcessing()
            return
        }

        if (processing == null) {
            processing = DynamicsProcessing(0, sessionId, null)
            processingSessionId = sessionId
        } else if (processingSessionId != sessionId) {
            releaseProcessing()
            processing = DynamicsProcessing(0, sessionId, null)
            processingSessionId = sessionId
        }

        updateCompressor()
        processing?.setEnabled(true)
    }

    private fun updateCompressor() {
        val effect = processing ?: return
        val config = effect.config
        if (!config.isMbcInUse || config.mbcBandCount <= 0) {
            throw IllegalStateException("Dynamics engine has no compressor bands")
        }

        for (channelIndex in 0 until effect.channelCount) {
            val compressor = DynamicsProcessing.Mbc(
                effect.getMbcByChannelIndex(channelIndex)
            )
            for (bandIndex in 0 until config.mbcBandCount) {
                val band = compressor.getBand(bandIndex)
                band.isEnabled = true
                band.attackTime = 15f
                band.releaseTime = 250f
                band.ratio = ratio.toFloat()
                band.threshold = thresholdDb.toFloat()
                band.kneeWidth = 6f
                band.noiseGateThreshold = -90f
                band.expanderRatio = 1f
                band.preGain = 0f
                band.postGain = makeupGainDb.toFloat()
                compressor.setBand(bandIndex, band)
            }
            effect.setMbcByChannelIndex(channelIndex, compressor)

            if (config.isLimiterInUse) {
                val limiter = DynamicsProcessing.Limiter(
                    effect.getLimiterByChannelIndex(channelIndex)
                )
                limiter.isEnabled = true
                limiter.attackTime = 1f
                limiter.releaseTime = 80f
                limiter.ratio = 20f
                limiter.threshold = -1f
                limiter.postGain = 0f
                effect.setLimiterByChannelIndex(channelIndex, limiter)
            }
        }
    }

    private fun releaseProcessing() {
        processing?.release()
        processing = null
        processingSessionId = null
    }

    companion object {
        const val CHANNEL_NAME = "de.stschiff.musicapp/audio_dynamics"
    }
}

private fun Map<*, *>.requiredBoolean(key: String): Boolean =
    this[key] as? Boolean
        ?: throw IllegalArgumentException("Missing boolean '$key'")

private fun Map<*, *>.requiredDouble(key: String): Double =
    (this[key] as? Number)?.toDouble()
        ?: throw IllegalArgumentException("Missing number '$key'")

private fun Map<*, *>.number(key: String): Number? =
    this[key] as? Number
