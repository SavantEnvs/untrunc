// Leak detection is off for every target (leaks are not the bug class fuzzed here); ASan and UBSan
// stay fully active. Linked into the sanitized untrunc build by mayhem/build.sh.
extern "C" int __lsan_is_turned_off() { return 1; }
