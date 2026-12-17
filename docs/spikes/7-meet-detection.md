# Spike 7: Meet detection on a real Mac

**Question.** Do window titles and the Core Audio process list find a Google
Meet call in Chrome and Safari, separate the lobby from the call, and see the
end of the call?

**Method.** On the person's Mac, with Screen Recording granted to the
terminal:

```sh
swift build
.build/debug/annotate meetings detect                      # no call open: "Meetings: none"
# open https://meet.google.com/new in Chrome, stay in the lobby, microphone off
.build/debug/annotate meetings detect                      # match, "in call: not yet"
# join the call
.build/debug/annotate meetings detect --json > /tmp/in-call.json
.build/debug/annotate meetings watch --seconds 120         # join, switch tabs, mute, then leave
```

Repeat the call part in Safari.

**Pass criteria.**

1. In the lobby: a match with the code, `in call: not yet`.
2. In the call: `Microphone in use by` lists a Chrome helper (Safari: `com.apple.WebKit.GPU`).
3. `watch` prints `started` within 5 s of joining.
4. A switch to another tab and a mute print nothing.
5. `ended` within 20 s of leaving.
6. One read takes less than 300 ms (`time .build/debug/annotate meetings detect`, process start included). The app reads every 2 s.

**Result.** Pending the real-Mac run.

**Decision.** Pending. Risk to check: if Chrome stops the microphone while
Meet is muted, a long mute ends the call. The fix then is to keep the call
while the Meet window title still has the code.
