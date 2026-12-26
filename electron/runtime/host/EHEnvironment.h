// What the environment may tell the host: nothing, unless main says so. A converted app may be started by another one, by a
// person's shell or by launchd, and none of them decides which page it shows or what it starts.
#import <Foundation/Foundation.h>

// Takes every variable whose name starts with EH_, and in a test host (EH_TEST_HOST) RECAULK_ENGINE and RECAULK_ENGINE_DEFER, out of
// the environment, and returns what they were. main calls it before anything else, so that neither the host, nor the app, nor what the app starts, has any.
NSDictionary *EHTakeEnvironment(void);
// What is left in it, for a preload's process.env. An entry that isn't text is left out.
NSDictionary *EHKeptEnvironment(void);

// A developer's switch for this host, by the name that the variable had: EH_DEBUG and the like. NULL, unless main has given it.
const char *EHSwitch(const char *name);
// Only the test host's main.m calls this (tests/electron/seams.sh). In the core there are no switches.
void EHSetSwitches(NSDictionary *switches);
