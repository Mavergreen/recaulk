#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#include <stdio.h>
#include <string.h>
static void show(const char *fw,const char *name) {
 char path[512];
 snprintf(path,sizeof path,"/System/Library/Frameworks/%s.framework/%s",fw,fw);
 void *h=dlopen(path,RTLD_NOW);
 if(!h&&!strcmp(fw,"CoreBluetooth"))h=dlopen("/System/Library/Frameworks/IOBluetooth.framework/Frameworks/CoreBluetooth.framework/CoreBluetooth",RTLD_NOW);
 NSString *const *slot=h?dlsym(h,name):NULL;
 if(!slot) slot=dlsym(RTLD_DEFAULT,name);
 Dl_info info={0};
 if(slot)dladdr(slot,&info);
 printf("DATA %s %s=%s %s\n",fw,name,slot&&[*slot isKindOfClass:[NSString class]]?[*slot UTF8String]:"<missing>",info.dli_fname?:"-");
}
int main(void){@autoreleasepool{
 if(![NSView class])return 1;
#define NAME(fw,k) show(#fw,#k);
#include "names.h"
}}
