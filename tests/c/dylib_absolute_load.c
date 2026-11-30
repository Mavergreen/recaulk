#include <CoreFoundation/CoreFoundation.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <string.h>

/* A dylib-only back-fill (build/dylib-only-backfills.txt): libRecaulkSystem.dylib's constructor fills it. */
extern char __NSDictionary0__struct[];

static const char *install_name(const struct mach_header_64 *h) {
	const struct load_command *lc = (const struct load_command *)(h + 1);
	for (uint32_t i = 0; i < h->ncmds; i++) {
		if (lc->cmd == LC_ID_DYLIB)
			return (const char *)lc + ((const struct dylib_command *)lc)->dylib.name.offset;
		lc = (const struct load_command *)((const char *)lc + lc->cmdsize);
	}
	return "(no LC_ID_DYLIB)";
}

/* Prints the path dyld loaded libRecaulkSystem.dylib from, then that image's install name, one per line. */
int main(void) {
	if (CFDictionaryGetCount((CFDictionaryRef)(void *)__NSDictionary0__struct) != 0) {
		puts("FAIL: the empty dictionary is not empty");
		return 1;
	}
	for (uint32_t i = 0; i < _dyld_image_count(); i++) {
		const char *path = _dyld_get_image_name(i);
		const char *leaf = strrchr(path, '/');
		if (leaf && strcmp(leaf, "/libRecaulkSystem.dylib") == 0) {
			printf("%s\n%s\n", path, install_name((const struct mach_header_64 *)_dyld_get_image_header(i)));
			return 0;
		}
	}
	puts("FAIL: no libRecaulkSystem.dylib among the loaded images");
	return 1;
}
