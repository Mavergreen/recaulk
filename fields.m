#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <dlfcn.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101000
@interface NSTextField (Probe)
@property NSLineBreakMode lineBreakMode;
@property BOOL usesSingleLineMode;
@property(copy) NSString *placeholderString;
@property(copy) NSAttributedString *placeholderAttributedString;
@end
#endif
int main(int argc,char **argv){@autoreleasepool{
 if(argc>1&&!dlopen(argv[1],RTLD_LOCAL|RTLD_NOW)){puts(dlerror());return 1;}
 for(NSString *s in @[@"setPlaceholderString:",@"placeholderString",@"setPlaceholderAttributedString:",@"placeholderAttributedString",@"lineBreakMode",@"setLineBreakMode:",@"usesSingleLineMode",@"setUsesSingleLineMode:"]){
  SEL sel=NSSelectorFromString(s);
  Method m=class_getInstanceMethod([NSTextField class],sel);
  printf("FIELD %s %s inherited=%d\n",s.UTF8String,m?method_getTypeEncoding(m):"-",m&&m==class_getInstanceMethod([NSControl class],sel));
 }
 if(![NSTextField instancesRespondToSelector:@selector(placeholderString)])return 0;
 [NSApplication sharedApplication];
 NSTextField *f=[NSTextField new];
 NSMutableString *s=[@"plain" mutableCopy];f.placeholderString=s;[s appendString:@"x"];
 printf("FIELD plain=%s rich=%s\n",f.placeholderString.UTF8String?: "-",f.placeholderAttributedString.string.UTF8String?: "-");
 NSMutableAttributedString *a=[[NSMutableAttributedString alloc]initWithString:@"rich" attributes:@{NSUnderlineStyleAttributeName:@1}];f.placeholderAttributedString=a;[a.mutableString appendString:@"x"];
 printf("FIELD plain=%s rich=%s attrs=%d\n",f.placeholderString.UTF8String?: "-",f.placeholderAttributedString.string.UTF8String?: "-",!![f.placeholderAttributedString attribute:NSUnderlineStyleAttributeName atIndex:0 effectiveRange:NULL]);
 f.placeholderString=nil;printf("FIELD clear=%d\n",!f.placeholderString&&!f.placeholderAttributedString);
 for(int i=0;i<2;i++){f.usesSingleLineMode=i;f.lineBreakMode=NSLineBreakByTruncatingTail;printf("FIELD single=%d cell=%d mode=%ld cell=%ld\n",f.usesSingleLineMode,[f.cell usesSingleLineMode],(long)f.lineBreakMode,(long)[f.cell lineBreakMode]);}
}}
