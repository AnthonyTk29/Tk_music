package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.audio.BaseAudioProcessor;
import java.nio.ByteBuffer;

/**
 * TK Music: deja sonar un solo lado de una canción estéreo, copiado a los dos
 * parlantes. Con SIDE_BOTH las muestras pasan idénticas. El lado se puede
 * cambiar mientras suena.
 */
final class ChannelSideAudioProcessor extends BaseAudioProcessor {
    static final int SIDE_BOTH = 0;
    static final int SIDE_LEFT = 1;
    static final int SIDE_RIGHT = 2;

    // Se cambia desde el hilo principal y se lee desde el de reproducción.
    private volatile int side = SIDE_BOTH;

    void setSide(int side) {
        this.side = side;
    }

    @Override
    protected AudioFormat onConfigure(AudioFormat inputAudioFormat) {
        // Lo mono y lo multicanal no tienen "un lado": no se tocan.
        boolean stereo16 = inputAudioFormat.encoding == C.ENCODING_PCM_16BIT
                && inputAudioFormat.channelCount == 2;
        return stereo16 ? inputAudioFormat : AudioFormat.NOT_SET;
    }

    @Override
    public void queueInput(ByteBuffer inputBuffer) {
        int size = inputBuffer.remaining();
        if (size == 0) return;
        ByteBuffer output = replaceOutputBuffer(size);
        int side = this.side;
        if (side == SIDE_BOTH) {
            output.put(inputBuffer);
        } else {
            while (inputBuffer.remaining() >= 4) {
                short left = inputBuffer.getShort();
                short right = inputBuffer.getShort();
                short kept = side == SIDE_LEFT ? left : right;
                output.putShort(kept);
                output.putShort(kept);
            }
        }
        output.flip();
    }
}
