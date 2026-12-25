// A converted app's launcher as plain Node: Electron's NodeMain in outline (shell/app/node_main.cc, v44.12.2).
//
// Not node::Start. It takes no flags, so SIGUSR1 would open the inspector whatever the fuse says; and it calls
// uv_setup_args, after which a program that sets process.title checks in with LaunchServices as the app.
#include "EHRunAsNode.h"

#include "node.h"
#include "uv.h"

#include <libproc.h>
#include <sysexits.h>
#include <unistd.h>

#include <climits>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

static_assert(NODE_MODULE_VERSION == 137, "this library is runasnode.137.dylib");

namespace {

// clang22 takes C23's #embed in C++ too
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
constexpr char kScript[] = {
#embed "../js/run-as-node.js"
};
#pragma clang diagnostic pop

// --- the environment

// What the runtime once set for its child Node, and that child's own children inherited. By name: a user may have others.
constexpr const char *kFormer[] = {"EH_APP_NAME",   "EH_APP_PATH", "EH_APP_VERSION",  "EH_BUNDLE_PATH",
                                   "EH_DEFAULT_UA", "EH_IPC_FD",   "EH_RESOURCE_PATH"};

// spec: electron/upstream/runtime/host/main.m -- it inserted Contents/Resources/libobjcShim.dylib and
//       Contents/Resources/preload/*.dylib of the converted app
bool WasInserted(std::string_view path) {
  constexpr std::string_view resources = ".app/Contents/Resources/";
  const size_t at = path.rfind(resources);
  if (at == path.npos) return false;
  std::string_view inside = path.substr(at + resources.size());
  if (inside == "libobjcShim.dylib") return true;
  if (!inside.starts_with("preload/") || !inside.ends_with(".dylib")) return false;
  return inside.find('/', strlen("preload/")) == inside.npos;
}

void RemoveFormer() {
  for (const char *name : kFormer) unsetenv(name);
  const char *value = getenv("DYLD_INSERT_LIBRARIES");
  if (!value) return;
  std::string kept;
  bool removed = false;
  std::string_view rest = value;
  for (bool more = true; more;) {
    const size_t colon = rest.find(':');
    more = colon != rest.npos;
    const std::string_view path = rest.substr(0, colon);
    if (more) rest.remove_prefix(colon + 1);
    if (WasInserted(path)) {
      removed = true;
    } else {
      if (!kept.empty()) kept += ':';
      kept += path;
    }
  }
  if (!removed) return;
  if (kept.empty()) unsetenv("DYLD_INSERT_LIBRARIES");
  else setenv("DYLD_INSERT_LIBRARIES", kept.c_str(), 1);
}

bool ProgramOf(pid_t pid, char real[PATH_MAX]) {
  char path[PROC_PIDPATHINFO_MAXSIZE];
  return proc_pidpath(pid, path, sizeof path) > 0 && realpath(path, real);
}

// Weaker than Electron, which compares code signatures: a program that forks and then execs the app passes. It could as
// well have passed -r.
bool ParentIsThisApp() {
  char parent[PATH_MAX], self[PATH_MAX];
  return ProgramOf(getppid(), parent) && ProgramOf(getpid(), self) && strcmp(parent, self) == 0;
}

void FilterEnvironment(const char *program, unsigned fuses) {
  RemoveFormer();
  if (!(fuses & EHFuseNodeOptions)) {
    unsetenv("NODE_OPTIONS");
    unsetenv("NODE_EXTRA_CA_CERTS");
  }
  if ((getenv("NODE_OPTIONS") || getenv("NODE_REPL_EXTERNAL_MODULE")) && !ParentIsThisApp()) {
    unsetenv("NODE_OPTIONS");
    unsetenv("NODE_REPL_EXTERNAL_MODULE");
    fprintf(stderr, "%s: NODE_OPTIONS and NODE_REPL_EXTERNAL_MODULE are ignored, because another program started this one\n",
            program);
  }
}

// --- the options

// The option's name as Node reads it: up to "=", and with "_" for "-" allowed.
std::string NameOf(std::string_view option) {
  std::string name(option.substr(0, option.find('=')));
  for (size_t i = 2; i < name.size(); i++)
    if (name[i] == '_') name[i] = '-';
  return name;
}

// As Electron does, this looks at every argument, the program's own among them.
const char *RefusedByElectron(const std::vector<std::string> &args) {
  static constexpr const char *refused[] = {"--enable-fips", "--force-fips", "--openssl-config", "--use-bundled-ca",
                                            "--use-openssl-ca"};
  for (size_t i = 1; i < args.size(); i++)
    for (const char *name : refused)
      if (NameOf(args[i]) == name) return name;
  return nullptr;
}

bool Inspects(const std::vector<std::string> &options) {
  for (const std::string &option : options)
    if (NameOf(option).starts_with("--inspect")) return true;
  return false;
}

// spec: Node v24.24.0 src/node_options.cc, ParseNodeOptionsEnvVar -- spaces part the words, except between double quotes,
//       where a backslash keeps the next character
std::vector<std::string> WordsOf(const char *value) {
  std::vector<std::string> words;
  bool quoted = false, starts = true;
  for (const char *c = value; *c; c++) {
    char kept = *c;
    if (kept == '\\' && quoted) {
      if (!*++c) break;
      kept = *c;
    } else if (kept == ' ' && !quoted) {
      starts = true;
      continue;
    } else if (kept == '"') {
      quoted = !quoted;
      continue;
    }
    if (starts) words.emplace_back();
    starts = false;
    words.back() += kept;
  }
  return words;
}

// --- starting

// The snapshot, or empty to start without one. FromBlob itself declines one of another Node version, but aborts on a file
// that isn't a snapshot at all.
node::EmbedderSnapshotData::Pointer ReadSnapshot(const char *path, const std::vector<std::string> &options) {
  constexpr uint32_t kMagic = 0x143da19;  // spec: Node v24.24.0 src/env.h, SnapshotData::kMagic
  for (const std::string &option : options)
    if (NameOf(option) == "--no-node-snapshot") return {};
  FILE *file = *path ? fopen(path, "rb") : nullptr;
  if (!file) return {};
  std::vector<char> blob;
  char part[65536];
  for (size_t n; (n = fread(part, 1, sizeof part, file)) > 0;) blob.insert(blob.end(), part, part + n);
  const bool failed = ferror(file);
  fclose(file);
  uint32_t magic;
  if (failed || blob.size() < sizeof magic) return {};
  memcpy(&magic, blob.data(), sizeof magic);
  if (magic != kMagic) return {};
  return node::EmbedderSnapshotData::FromBlob(blob);
}

// Node calls this in the main thread and in each worker.
void Prepare(v8::Isolate *isolate, v8::Local<v8::Value> process, v8::Local<v8::Value> require, unsigned fuses) {
  v8::HandleScope handles(isolate);
  v8::Local<v8::Context> context = isolate->GetCurrentContext();
  auto text = [isolate](std::string_view s) {
    return v8::String::NewFromUtf8(isolate, s.data(), v8::NewStringType::kNormal, static_cast<int>(s.size()))
        .ToLocalChecked();
  };
  v8::Local<v8::String> names[] = {text("process"), text("require"), text("forks"), text("inspects")};
  v8::Local<v8::Value> values[] = {process, require, v8::Boolean::New(isolate, fuses & EHFuseRunAsNode),
                                   v8::Boolean::New(isolate, fuses & EHFuseInspect)};
  v8::ScriptOrigin origin(text("recaulk:run-as-node"));
  v8::ScriptCompiler::Source source(text({kScript, sizeof kScript}), origin);
  v8::Local<v8::Function> function;
  // A failure leaves its exception to Node, which reports it and ends
  if (v8::ScriptCompiler::CompileFunction(context, &source, 4, names).ToLocal(&function))
    (void)function->Call(context, v8::Undefined(isolate), 4, values);
}

int Run(node::InitializationResult *node, const EHNodeFacts *facts, unsigned fuses) {
  node::EmbedderSnapshotData::Pointer snapshot = ReadSnapshot(facts->snapshot, node->exec_args());
  uint64_t flags = node::EnvironmentFlags::kDefaultFlags;
  // Without the handler the signal stays blocked, as Node's start left it
  if (!(fuses & EHFuseInspect)) flags |= node::EnvironmentFlags::kNoStartDebugSignalHandler;
  const auto environment_flags = static_cast<node::EnvironmentFlags::Flags>(flags);

  std::vector<std::string> errors;
  std::unique_ptr<node::CommonEnvironmentSetup> setup =
      snapshot ? node::CommonEnvironmentSetup::CreateFromSnapshot(node->platform(), &errors, snapshot.get(), node->args(),
                                                                 node->exec_args(), environment_flags)
               : node::CommonEnvironmentSetup::Create(node->platform(), &errors, node->args(), node->exec_args(),
                                                      environment_flags);
  if (!setup) {
    for (const std::string &error : errors) fprintf(stderr, "%s: %s\n", node->args()[0].c_str(), error.c_str());
    return 1;
  }
  uv_loop_configure(setup->event_loop(), UV_METRICS_IDLE_TIME);

  int status;
  v8::Isolate *isolate = setup->isolate();
  {
    v8::Locker locker(isolate);
    v8::Isolate::Scope isolate_scope(isolate);
    v8::HandleScope handles(isolate);
    v8::Context::Scope context_scope(setup->context());
    // No callback: Node chooses its own main script, from the arguments
    (void)node::LoadEnvironment(
        setup->env(), node::StartExecutionCallback{},
        [fuses](node::Environment *, v8::Local<v8::Value> process, v8::Local<v8::Value> require) {
          Prepare(v8::Isolate::GetCurrent(), process, require, fuses);
        });
    status = node::SpinEventLoop(setup->env()).FromMaybe(1);
  }
  node::Stop(setup->env());
  return status;
}

}  // namespace

extern "C" __attribute__((visibility("default"))) int recaulk_run_as_node(int argc, char **argv, const EHNodeFacts *facts,
                                                                          unsigned fuses) {
  const std::vector<std::string> args(argv, argv + argc);
  const char *program = argc > 0 ? argv[0] : "node";
  char why[4096];
  if (argc < 1) snprintf(why, sizeof why, "started without a name");
  if (argc < 1 || EHNodeImagesCheck(facts, why, sizeof why) != 0) {
    fprintf(stderr, "%s: %s\n", program, why);
    return EX_CONFIG;
  }
  // Node's own status for a bad option, and Electron's for these
  constexpr int kBadOption = 9;
  if (const char *option = RefusedByElectron(args)) {
    fprintf(stderr, "%s: %s is not supported in Electron\n", program, option);
    return kBadOption;
  }
  FilterEnvironment(program, fuses);
  const char *options = getenv("NODE_OPTIONS");
  bool inspects = options && Inspects(WordsOf(options));

  std::shared_ptr<node::InitializationResult> node;
  if (!inspects || (fuses & EHFuseInspect)) {
    // Electron has no code that reads this file. Node reads it only here, and a child may want it
    const char *value = getenv("OPENSSL_CONF");
    const std::string kept = value ? value : "";
    unsetenv("OPENSSL_CONF");
    node = node::InitializeOncePerProcess(args);
    if (value) setenv("OPENSSL_CONF", kept.c_str(), 1);

    for (const std::string &error : node->errors()) fprintf(stderr, "%s: %s\n", program, error.c_str());
    if (node->early_return()) return node->exit_code();
    // Only Node can tell its own options from the program's
    inspects = Inspects(node->exec_args());
  }
  int status = kBadOption;
  if (inspects && !(fuses & EHFuseInspect))
    fprintf(stderr, "%s: --inspect is not supported: this app turns the inspector off\n", program);
  else
    status = Run(node.get(), facts, fuses);
  if (node) node::TearDownOncePerProcess();
  return status;
}
