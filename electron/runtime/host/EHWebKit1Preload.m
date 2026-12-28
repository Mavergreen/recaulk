#import "EHWebKit1Preload.h"

NSString *EHWebKit1PreloadText(NSString *script) {
    NSMutableString *source = [NSMutableString string];
    [source appendString:@"\n;(function(){ try {\n"];
    [source appendString:@"var module = {exports:{}}; var exports = module.exports;\n"];
    // Defined inline rather than read from window, so the preload has a
    // usable process object even if the runtime bailed out in this frame.
    [source appendString:@"var process = window.process || {env:{},platform:'darwin',arch:'x64',type:'renderer',versions:{},argv:[],nextTick:function(f){setTimeout(f,0);},on:function(){},once:function(){},cwd:function(){return '/';}};\n"];
    // Fill in anything the object is missing rather than replacing it.
    [source appendString:@"if (!process.env) { process.env = {}; }\n"];
    [source appendString:@"if (!process.argv) { process.argv = []; }\n"];
    [source appendString:@"if (!process.versions) { process.versions = {electron:'28.0.0-webkit', chrome:'120.0.0.0', node:'24.6.0'}; }\n"];
    [source appendString:@"if (!process.platform) { process.platform = 'darwin'; }\n"];
    [source appendString:@"if (!process.nextTick) { process.nextTick = function(f){ setTimeout(f,0); }; }\n"];
    [source appendString:@"if (!process.on) { process.on = function(){}; }\n"];
    [source appendString:@"var require = (window.__electronRuntime && window.__electronRuntime.require) || function(){ return {}; };\n"];
    [source appendString:script];
    [source appendString:@"\n} catch (e) { window.__electronHostBridge.preloadFailed(String(e)); } })();\n"];
    return source;
}
