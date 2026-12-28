# Keep the JNI bridge classes and all methods called from/into libRaavuEngineJNI.so intact under R8.
-keep class local.example.raavu.engine.NativeEngine {
    native <methods>;
    public <methods>;
}
-keep class local.example.raavu.ble.RadioBridgeHost {
    public java.lang.String queryStateJson();
    public java.lang.String startScan(long);
    public void stopScan(long);
    public java.lang.String connect(long, java.lang.String, long);
    public java.lang.String discover(long, long);
    public java.lang.String write(long, long, java.lang.String, java.lang.String, byte[], long);
    public void disconnect(long);
    public void onStateChanged(java.lang.String);
}
