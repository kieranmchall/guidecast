package io.flutter.plugin.common;

public abstract class MethodChannel {
    public interface MethodCallHandler {
        void onMethodCall(MethodCall call, Result result);
    }
    public void invokeMethod(String name, Object arguments) { invokeMethod(name, arguments, null); }
    public interface Result {
        void success(Object value);
        void error(String code, String message, Object details);
        void notImplemented();
    }
    public abstract void invokeMethod(String name, Object arguments, Result result);
}
