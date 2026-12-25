package local.tvsideload;

interface Progress {
    void update(String message);
    boolean cancelled();
}
