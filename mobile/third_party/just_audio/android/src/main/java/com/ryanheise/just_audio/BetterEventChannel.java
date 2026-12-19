package com.ryanheise.just_audio;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.EventChannel.EventSink;

public class BetterEventChannel implements EventSink {
    private volatile EventSink eventSink;

	public BetterEventChannel(final BinaryMessenger messenger, final String id) {
        EventChannel eventChannel = new EventChannel(messenger, id);
        eventChannel.setStreamHandler(new EventChannel.StreamHandler() {
            @Override
            public void onListen(final Object arguments, final EventSink eventSink) {
                BetterEventChannel.this.eventSink = eventSink;
            }

            @Override
            public void onCancel(final Object arguments) {
                eventSink = null;
            }
        });
	}

    @Override
    public void success(Object event) {
        final EventSink sink = eventSink;
        if (sink != null) sink.success(event);
    }

    @Override
    public void error(String errorCode, String errorMessage, Object errorDetails) {
        final EventSink sink = eventSink;
        if (sink != null) sink.error(errorCode, errorMessage, errorDetails);
    }

    @Override
    public void endOfStream() {
        final EventSink sink = eventSink;
        if (sink != null) sink.endOfStream();
    }
}
