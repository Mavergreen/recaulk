// spec: electron/content/grammar.md "The recorded set", rule 6 -- a file on the disk, as the receipt would name it
#ifndef EHDISK_H
#define EHDISK_H
#include <stddef.h>

// platform: HFS+ gives a name back in its own letter case and decomposed, and the receipt has the same name composed. So
//           nothing may compare a disk's name with a receipt's by its bytes. EHNameSame, in EHNames.h, tells whether the
//           two are one name, and what that relies on, and EHAcceptCreation compares a preload that way.
// RESOURCES is as in EHReceiptOpen. PATH is absolute and there, and every link and ".." in it is followed. Each writes the
// name as the disk has it into OUT and returns 1, or returns 0 with OUT empty: where there is no such file, where it is
// outside, or without ROOM.

// For the engine: relative to the payload's parent, as in "app.asar/p.js", which is a creation's `preload`. Where two of
// app, app.asar and app.asar.unpacked are one directory, the first has it. 0 is `false` in a creation; but a preload that
// is not absolute is "" there, and never comes here.
int EHPayloadPath(const char *resources, const char *path, char *out, size_t room);
// For the loader: relative to the bundle, as files.outputs has it. It compares this by EHNameSame with the paths in
// files.load_before and requirements.node when an addon is opened. The library makes no such comparison itself.
// 0 is the same for a file that isn't there, one outside the bundle and one without ROOM, so give PATH_MAX. RESOURCES must not
// end in "/". For an addon that is being opened, 0 means that no receipt speaks of it: the loader refuses to open it, and goes on
// to neither the comparison nor dlopen. A directory gets a name too, and matches no record.
int EHBundlePath(const char *resources, const char *path, char *out, size_t room);
#endif
