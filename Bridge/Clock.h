#import <AppKit/AppKit.h>

// nil means unavailable. An empty array means the system clock is hidden.
NSArray<NSViewController *> * _Nullable BDClockControllers(void);
void BDTickClock(NSViewController * _Nonnull clock);
