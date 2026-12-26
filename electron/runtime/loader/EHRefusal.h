// spec: electron/launcher/README.md "Refusing" -- the runtime's own refusals, in the launcher's way: it says so, and exits 78
#ifndef EHREFUSAL_H
#define EHREFUSAL_H

// One line, "recaulk-electron: SUBJECT: WHY", to stderr and the system log and, with DIALOG, in a dialog too, which it waits
// for. A process shows one dialog at most. Returns 78, EX_CONFIG, for the entry to return. Neither a stderr that nobody
// reads nor a stuck syslogd holds it for more than a few seconds.
int EHRefuse(const char *subject, const char *why, int dialog);

// Shows it, and returns when somebody has closed it or after five minutes. A test build has another in its place.
void EHDialog(const char *message);
#endif
