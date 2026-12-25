package local.tvsideload;

/** An error whose message is shown to the user as it is. */
class Fail extends Exception {
    Fail(String message) { super(message); }
}
