// spec: electron/runtime/loader/EHRefusal.h -- two refusals in one process, as when an app's code goes on after the first
#include "EHRefusal.h"

int main(void) {
    EHRefuse("one", "first", 1);
    return EHRefuse("two", "second\nline", 1);
}
