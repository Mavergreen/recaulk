# What a person checks before the launcher is frozen

Only on a disposable 10.9.5 guest with its screen in view, never on a machine someone uses: these show the real dialog,
and one can crash `taskgated`. Record the date, the guest's `sw_vers` and what was seen. Everything here is UNVERIFIED
until then.

Build the launcher with `build/build-electron-launcher.sh`, copy it to `Some.app/Contents/MacOS/Some` with an ordinary
`Info.plist`, and have no runtime beside the app or installed.

1. **The look.** Open the app from the Finder. Is the dialog in front of the other windows, with the whole sentence, the
   stop icon and one OK button? What does the Dock show while it waits? After OK, is the app gone from the Dock?
2. **The dialog's own limit.** This ends after 5 seconds, untouched:

   ```
   time osascript -e 'display dialog "x" buttons {"OK"} default button 1 with icon stop giving up after 5'
   ```
3. **A killed launcher.** Start the app, `kill` the launcher and leave the dialog alone. It is gone 300 seconds after it
   appeared, and no `osascript` is left.
4. **The launcher's limit.** Start the app and leave it alone. After 300 seconds the dialog is gone and the status is 78.
5. **No GUI session.** Run the program over ssh with nobody logged in at the screen. The line is on stderr and in the
   system log, and the status is 78. How long does it take?
6. **A damaged runtime.** With a text file at the installed path, the app shows the same dialog, which says to install
   the latest Recaulk.
7. **A stuck system log.** Never outside the disposable guest: this stops `syslogd`, on which much else may wait. The
   first line starts it again by itself after 30 seconds, since a `sudo` typed meanwhile may wait on it too.

   ```
   sudo sh -c 'p=$(pgrep -x syslogd); kill -STOP $p; sleep 30; kill -CONT $p' & sleep 2
   ps -axo state,comm | grep '[s]yslogd'
   time ELECTRON_RUN_AS_NODE=1 Some.app/Contents/MacOS/Some; echo "status $?"
   wait; ps -axo state,comm | grep '[s]yslogd'
   ```

   The first `ps` says `T`, stopped. The launcher shows no dialog and ends with 78 within about 2 seconds. Note whether it
   took about 1 second, which shows that it did wait on the log. The last `ps` no longer says `T`.
8. **A path too long to open**, with nothing else running in the guest: `RECAULK_LAUNCHER_LONG_PATHS=1` and
   `tests/electron-launcher-guest-test.sh`, as the CI job runs it otherwise. It passes and skips nothing.
9. **A signed app at a long path**, last, since it may end the guest's session. An app signed as conversion signs it,
   whose program's path is 1018 bytes or more. Unsigned, 10.9.5 kills it and `taskgated` crashes; does it signed?
