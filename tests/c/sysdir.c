/* sysdir's enumeration answers as 10.9's NSSystemDirectories enumeration, for every directory and domain mask. */
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <NSSystemDirectories.h>
#include <sysdir.h>

#define SAME(a, b) typedef char same_##a[(int)a == (int)b ? 1 : -1]
SAME(SYSDIR_DIRECTORY_APPLICATION, NSApplicationDirectory);
SAME(SYSDIR_DIRECTORY_DEMO_APPLICATION, NSDemoApplicationDirectory);
SAME(SYSDIR_DIRECTORY_DEVELOPER_APPLICATION, NSDeveloperApplicationDirectory);
SAME(SYSDIR_DIRECTORY_ADMIN_APPLICATION, NSAdminApplicationDirectory);
SAME(SYSDIR_DIRECTORY_LIBRARY, NSLibraryDirectory);
SAME(SYSDIR_DIRECTORY_DEVELOPER, NSDeveloperDirectory);
SAME(SYSDIR_DIRECTORY_USER, NSUserDirectory);
SAME(SYSDIR_DIRECTORY_DOCUMENTATION, NSDocumentationDirectory);
SAME(SYSDIR_DIRECTORY_DOCUMENT, NSDocumentDirectory);
SAME(SYSDIR_DIRECTORY_CORESERVICE, NSCoreServiceDirectory);
SAME(SYSDIR_DIRECTORY_AUTOSAVED_INFORMATION, NSAutosavedInformationDirectory);
SAME(SYSDIR_DIRECTORY_DESKTOP, NSDesktopDirectory);
SAME(SYSDIR_DIRECTORY_CACHES, NSCachesDirectory);
SAME(SYSDIR_DIRECTORY_APPLICATION_SUPPORT, NSApplicationSupportDirectory);
SAME(SYSDIR_DIRECTORY_DOWNLOADS, NSDownloadsDirectory);
SAME(SYSDIR_DIRECTORY_INPUT_METHODS, NSInputMethodsDirectory);
SAME(SYSDIR_DIRECTORY_MOVIES, NSMoviesDirectory);
SAME(SYSDIR_DIRECTORY_MUSIC, NSMusicDirectory);
SAME(SYSDIR_DIRECTORY_PICTURES, NSPicturesDirectory);
SAME(SYSDIR_DIRECTORY_PRINTER_DESCRIPTION, NSPrinterDescriptionDirectory);
SAME(SYSDIR_DIRECTORY_SHARED_PUBLIC, NSSharedPublicDirectory);
SAME(SYSDIR_DIRECTORY_PREFERENCE_PANES, NSPreferencePanesDirectory);
SAME(SYSDIR_DIRECTORY_ALL_APPLICATIONS, NSAllApplicationsDirectory);
SAME(SYSDIR_DIRECTORY_ALL_LIBRARIES, NSAllLibrariesDirectory);
SAME(SYSDIR_DOMAIN_MASK_USER, NSUserDomainMask);
SAME(SYSDIR_DOMAIN_MASK_LOCAL, NSLocalDomainMask);
SAME(SYSDIR_DOMAIN_MASK_NETWORK, NSNetworkDomainMask);
SAME(SYSDIR_DOMAIN_MASK_SYSTEM, NSSystemDomainMask);
SAME(SYSDIR_DOMAIN_MASK_ALL, NSAllDomainsMask);
typedef char same_size[sizeof(sysdir_search_path_enumeration_state) == sizeof(NSSearchPathEnumerationState) ? 1 : -1];

int main(void) {
    unsigned int dirs[24], masks[17], d, m, n = 0, steps, paths = 0;
    int failures = 0;
    for (d = 1; d <= 22; d++) dirs[n++] = d;
    dirs[n++] = 100;
    dirs[n++] = 101;
    for (m = 0; m < 16; m++) masks[m] = m;
    masks[16] = 0x0ffff;
    for (d = 0; d < 24; d++) {
        for (m = 0; m < 17; m++) {
            char ours[PATH_MAX], theirs[PATH_MAX];
            sysdir_search_path_enumeration_state s = sysdir_start_search_path_enumeration(dirs[d], masks[m]);
            NSSearchPathEnumerationState t = NSStartSearchPathEnumeration(dirs[d], masks[m]);
            for (steps = 0; ; steps++) {
                if (s != t) {
                    fprintf(stderr, "FAIL: directory %u, mask 0x%x, step %u: state %u, NSSystemDirectories' %u\n",
                            dirs[d], masks[m], steps, s, t);
                    failures++;
                    break;
                }
                if (s == 0) break;
                if (steps == 64) { fprintf(stderr, "FAIL: directory %u, mask 0x%x: no end after 64 paths\n", dirs[d], masks[m]); failures++; break; }
                memset(ours, 'o', sizeof ours);
                memset(theirs, 't', sizeof theirs);
                s = sysdir_get_next_search_path_enumeration(s, ours);
                t = NSGetNextSearchPathEnumeration(t, theirs);
                if (s != 0 && t != 0 && strcmp(ours, theirs) != 0) {
                    fprintf(stderr, "FAIL: directory %u, mask 0x%x, step %u: \"%s\", NSSystemDirectories' \"%s\"\n",
                            dirs[d], masks[m], steps, ours, theirs);
                    failures++;
                }
                paths += s != 0;
            }
        }
    }
    if (paths == 0) { fprintf(stderr, "FAIL: no combination enumerated a path\n"); failures++; }
    if (failures) return 1;
    printf("sysdir OK: %u paths over 24 directories and 17 masks\n", paths);
    return 0;
}
