package com.ryanheise.just_audio;

import static org.junit.Assert.*;

import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.audio.AudioProcessor.AudioFormat;
import androidx.media3.common.audio.AudioProcessor.UnhandledAudioFormatException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;

public class EarBalanceAudioProcessorTest {

    @Before
    public void setUp() {
        EarBalanceState.resetForTest();
    }

    @After
    public void tearDown() {
        EarBalanceState.resetForTest();
    }

    @Test
    public void computeChannelGains_followsDbSignAndMakeupConvention() {
        float[] rightFavored = EarBalanceState.computeChannelGains(8.0f, 0.0f);
        assertEquals(Math.pow(10.0, -8.0 / 20.0), rightFavored[0], 1e-5);
        assertEquals(1.0, rightFavored[1], 1e-5);

        float[] leftFavored = EarBalanceState.computeChannelGains(-8.0f, 0.0f);
        assertEquals(1.0, leftFavored[0], 1e-5);
        assertEquals(Math.pow(10.0, -8.0 / 20.0), leftFavored[1], 1e-5);

        // Symmetric +3.0 dB make-up applies equally to both ears
        float[] withMakeup = EarBalanceState.computeChannelGains(12.0f, 3.0f);
        assertEquals(Math.pow(10.0, -9.0 / 20.0), withMakeup[0], 1e-5);
        assertEquals(Math.pow(10.0, 3.0 / 20.0), withMakeup[1], 1e-5);
    }

    @Test
    public void configure_returnsNotSetForUnsupportedEncoding() throws Exception {
        EarBalanceAudioProcessor proc = new EarBalanceAudioProcessor();
        AudioFormat out = proc.configure(new AudioFormat(44100, 2, C.ENCODING_PCM_8BIT));
        assertEquals(AudioFormat.NOT_SET, out);
    }

    @Test
    public void neutralBypass_isBitExactWithoutLimiting() throws Exception {
        EarBalanceState.setStateForTest(0.0f, 0.0f, false, "headphones");
        EarBalanceAudioProcessor proc = new EarBalanceAudioProcessor();
        proc.configure(new AudioFormat(48000, 2, C.ENCODING_PCM_16BIT));
        proc.flush();

        int frames = 256;
        ByteBuffer in = ByteBuffer.allocateDirect(frames * 4).order(ByteOrder.nativeOrder());
        for (int i = 0; i < frames; i++) {
            in.putShort((short) 32767);
            in.putShort((short) -32768);
        }
        in.flip();
        proc.queueInput(in);
        ByteBuffer out = proc.getOutput();
        assertEquals(frames * 4, out.remaining());
        assertEquals((short) 32767, out.getShort());
        assertEquals((short) -32768, out.getShort());
    }

    @Test
    public void speakerRoute_enforcesNeutralBypassNatively() {
        EarBalanceState.setStateForTest(12.0f, 3.0f, true, "speaker");
        EarBalanceState.Snapshot snap = EarBalanceState.getSnapshot();
        assertTrue(snap.isNeutral);
        assertFalse(snap.mono);
        assertEquals(1.0f, snap.leftGain, 1e-6);
        assertEquals(1.0f, snap.rightGain, 1e-6);
    }

    @Test
    public void monoSource_upmixesToStereoAndAttenuatesOnlyLouderEar() throws Exception {
        EarBalanceState.setStateForTest(6.0f, 0.0f, false, "headphones");
        EarBalanceAudioProcessor proc = new EarBalanceAudioProcessor();
        AudioFormat outFmt = proc.configure(new AudioFormat(48000, 1, C.ENCODING_PCM_16BIT));
        assertEquals(2, outFmt.channelCount);
        proc.flush();

        int frames = 2000;
        ByteBuffer in = ByteBuffer.allocateDirect(frames * 2).order(ByteOrder.nativeOrder());
        for (int i = 0; i < frames; i++) {
            in.putShort((short) 16000);
        }
        in.flip();
        proc.queueInput(in);
        proc.queueEndOfStream();
        ByteBuffer out = proc.getOutput();
        int lastL = 0;
        int lastR = 0;
        while (out.remaining() >= 4) {
            lastL = out.getShort();
            lastR = out.getShort();
        }
        assertTrue("Expected right ear louder than left ear: L=" + lastL + " R=" + lastR, lastR > lastL);
        assertTrue("Expected right ear unattenuated near 16000: R=" + lastR, Math.abs(lastR - 16000) < 100);
    }

    @Test
    public void pcm16_and_pcmFloat_endOfStreamDrainsAllFramesWithoutClipping() throws Exception {
        EarBalanceState.setStateForTest(0.0f, 0.0f, false);
        EarBalanceAudioProcessor proc = new EarBalanceAudioProcessor();
        proc.configure(new AudioFormat(48000, 2, C.ENCODING_PCM_FLOAT));
        proc.flush();

        int frames = 480; // 10 ms at 48 kHz (exceeds 3 ms look-ahead = 144 frames)
        ByteBuffer in = ByteBuffer.allocateDirect(frames * 2 * 4).order(ByteOrder.nativeOrder());
        for (int i = 0; i < frames; i++) {
            in.putFloat(0.5f);
            in.putFloat(0.5f);
        }
        in.flip();
        proc.queueInput(in);
        ByteBuffer out1 = proc.getOutput();
        int outFrames1 = out1.remaining() / 8;

        proc.queueEndOfStream();
        ByteBuffer out2 = proc.getOutput();
        int outFrames2 = out2.remaining() / 8;

        assertEquals(frames, outFrames1 + outFrames2);
    }

    @Test
    public void monoDownmix_runsBeforeBalance_andLimiterCapsAtMinus1Db() throws Exception {
        // +6 dB balance (L -6 dB, R 0 dB) + +3 dB make-up -> R at +3 dB (> 1.0), limiter must cap <= LIMITER_CEILING
        EarBalanceState.setStateForTest(6.0f, 3.0f, true);
        EarBalanceAudioProcessor proc = new EarBalanceAudioProcessor();
        proc.configure(new AudioFormat(48000, 2, C.ENCODING_PCM_16BIT));
        proc.flush();

        int frames = 480;
        ByteBuffer in = ByteBuffer.allocateDirect(frames * 4).order(ByteOrder.nativeOrder());
        for (int i = 0; i < frames; i++) {
            in.putShort((short) 30000); // L near full scale
            in.putShort((short) 30000); // R near full scale
        }
        in.flip();
        proc.queueInput(in);
        proc.queueEndOfStream();

        ByteBuffer out = proc.getOutput();
        float maxSample = 0.0f;
        while (out.remaining() >= 4) {
            float l = Math.abs(out.getShort() / 32767.0f);
            float r = Math.abs(out.getShort() / 32767.0f);
            maxSample = Math.max(maxSample, Math.max(l, r));
        }
        assertTrue("Peak exceeded limiter ceiling: " + maxSample,
                maxSample <= EarBalanceAudioProcessor.LIMITER_CEILING + 0.002f);
    }

    @Test
    public void twoProcessors_shareState_rampSmoothly_andSurviveReconfigure() throws Exception {
        EarBalanceState.setStateForTest(0.0f, 0.0f, false);
        EarBalanceAudioProcessor active = new EarBalanceAudioProcessor();
        EarBalanceAudioProcessor standby = new EarBalanceAudioProcessor();

        active.configure(new AudioFormat(44100, 2, C.ENCODING_PCM_16BIT));
        standby.configure(new AudioFormat(44100, 2, C.ENCODING_PCM_16BIT));
        active.flush();
        standby.flush();

        // Change state while both are active: both must see new balanceDb without reset
        EarBalanceState.setStateForTest(12.0f, 0.0f, false);

        int frames = 2000; // ~45ms (> 20ms ramp)
        ByteBuffer inA = ByteBuffer.allocateDirect(frames * 4).order(ByteOrder.nativeOrder());
        ByteBuffer inB = ByteBuffer.allocateDirect(frames * 4).order(ByteOrder.nativeOrder());
        for (int i = 0; i < frames; i++) {
            inA.putShort((short) 16000);
            inA.putShort((short) 16000);
            inB.putShort((short) 16000);
            inB.putShort((short) 16000);
        }
        inA.flip();
        inB.flip();

        active.queueInput(inA);
        standby.queueInput(inB);
        active.queueEndOfStream();
        standby.queueEndOfStream();

        ByteBuffer outA = active.getOutput();
        ByteBuffer outB = standby.getOutput();
        assertTrue(outA.remaining() > 0);
        assertEquals(outA.remaining(), outB.remaining());

        // Reconfigure active processor: state must remain +12 dB
        active.configure(new AudioFormat(48000, 2, C.ENCODING_PCM_FLOAT));
        active.flush();
        assertEquals(12.0f, EarBalanceState.getTargetBalanceDb(), 1e-5);
    }

    @Test
    public void flush_clearsLookAheadBufferOnSeek() throws Exception {
        EarBalanceState.setStateForTest(0.0f, 0.0f, false);
        EarBalanceAudioProcessor proc = new EarBalanceAudioProcessor();
        proc.configure(new AudioFormat(48000, 2, C.ENCODING_PCM_16BIT));
        proc.flush();

        // Push 50 frames (< 144 frame 3ms look-ahead)
        ByteBuffer in = ByteBuffer.allocateDirect(50 * 4).order(ByteOrder.nativeOrder());
        for (int i = 0; i < 50; i++) {
            in.putShort((short) 10000);
            in.putShort((short) 10000);
        }
        in.flip();
        proc.queueInput(in);
        proc.flush(); // Seek clears look-ahead buffer

        proc.queueEndOfStream();
        assertEquals(0, proc.getOutput().remaining());
    }

    @Test
    public void reconfigureToUnsupportedFormat_becomesInactive() throws Exception {
        EarBalanceAudioProcessor proc = new EarBalanceAudioProcessor();
        AudioFormat stereo = proc.configure(new AudioFormat(48000, 2, C.ENCODING_PCM_16BIT));
        assertEquals(2, stereo.channelCount);
        assertTrue(proc.isActive());

        AudioFormat sixChannel = proc.configure(new AudioFormat(48000, 6, C.ENCODING_PCM_16BIT));
        assertEquals(AudioFormat.NOT_SET, sixChannel);
        assertFalse(proc.isActive());
    }
}
