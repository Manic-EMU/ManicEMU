// SPDX-License-Identifier: GPL-3.0+

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// DualShock 2 buttons. Raw values match PCSX2's pad bind indices.
typedef NS_ENUM(NSInteger, ARMSX2Button) {
    ARMSX2ButtonUp = 0,
    ARMSX2ButtonRight,
    ARMSX2ButtonDown,
    ARMSX2ButtonLeft,
    ARMSX2ButtonTriangle,
    ARMSX2ButtonCircle,
    ARMSX2ButtonCross,
    ARMSX2ButtonSquare,
    ARMSX2ButtonSelect,
    ARMSX2ButtonStart,
    ARMSX2ButtonL1,
    ARMSX2ButtonL2,
    ARMSX2ButtonR1,
    ARMSX2ButtonR2,
    ARMSX2ButtonL3,
    ARMSX2ButtonR3,
    ARMSX2ButtonAnalog,
};

typedef NS_ENUM(NSInteger, ARMSX2State) {
    ARMSX2StateStopped = 0,
    ARMSX2StateStarting,
    ARMSX2StateRunning,
    ARMSX2StatePaused,
    ARMSX2StateStopping,
};

// The core builds with -fvisibility=hidden; public classes must opt back in to be exported.
#define ARMSX2_EXPORT __attribute__((visibility("default")))

/// View ARMSX2 renders into. Size changes are forwarded to the GS automatically.
ARMSX2_EXPORT
@interface ARMSX2MetalView : UIView
@end

ARMSX2_EXPORT
@interface ARMSX2Core : NSObject

@property (class, nonatomic, readonly) ARMSX2Core *sharedInstance NS_SWIFT_NAME(shared);

// MARK: - Configuration (read when a game starts)

/// Root for memory cards, save states, caches and settings.
@property (nonatomic, copy) NSString *dataDirectory;
/// Directory that contains the BIOS image.
@property (nonatomic, copy) NSString *biosDirectory;
/// BIOS image file name inside `biosDirectory`.
@property (nonatomic, copy) NSString *biosFileName;
/// Whether the process may create executable memory. YES runs the ARMSX2 arm64 EE/IOP/VU recompilers
/// with fastmem; if the JIT grant turns out to be gone at start, the game boots on the interpreters instead.
/// NO runs the interpreters, using the fast paths below.
@property (nonatomic) BOOL jitAvailable;
/// Block-caching EE interpreter and VU1 interpreter fast paths. Only used while the recompilers are off. Defaults to YES.
@property (nonatomic) BOOL fastInterpreter;
/// Interpreter EE clock as a percentage of nominal, 25 to 100. 100 = default.
/// ARMSX2 has no such clock divider, so the value is stored and ignored; use `eeCycleRate` instead.
@property (nonatomic) NSInteger eeCyclePercent;
/// Internal resolution multiplier for the hardware renderer (1 = native).
@property (nonatomic) NSInteger upscaleMultiplier;
/// EE cycle rate speedhack, -3 (slowest) to 3. 0 = default.
@property (nonatomic) NSInteger eeCycleRate;
/// EE cycle skip speedhack, 0 to 3.
@property (nonatomic) NSInteger eeCycleSkip;
/// Applies bundled widescreen patches when available.
@property (nonatomic) BOOL widescreenPatches;

/// Overrides one setting for the next start. Pass nil to remove a previous override.
///
/// There is no whitelist. `section` and `key` are the same names ARMSX2 writes in its INI,
/// and `value` is always text. Bools accept `true`/`false`/`yes`/`no`/`on`/`off`/`1`/`0`
/// (case insensitive). Integers and floats are decimal text. A key this build does not read is stored and ignored.
/// Call it before `startWithGamePath:`. It is applied after the built-in defaults and the properties above, so it wins.
/// While a game is running or paused, the same call also writes the live settings and applies them on the CPU thread.
/// Overrides are kept in memory only.
///
/// The base configuration is rebuilt on every start: upstream defaults from `VMManager::SetDefaultSettings`,
/// then the ARMSX2 iOS defaults (renderer Metal, Cubeb audio), then the CPU mode from `jitAvailable`,
/// then the properties above, then the overrides. It is written to `<dataDirectory>/inis/ARMSX2Core.ini`
/// for reference and never read back. Per-game files in `<dataDirectory>/gamesettings` are applied as usual.
///
/// Properties already cover: `fastInterpreter` = `EmuCore/CPU/Recompiler` `EnableFastInterp`,
/// `eeCycleRate` / `eeCycleSkip` = `EmuCore/Speedhacks`,
/// `upscaleMultiplier` = `EmuCore/GS` `upscale_multiplier`, `widescreenPatches` = `EmuCore` `EnableWideScreenPatches`.
///
/// Bool keys, unless noted:
/// - `EmuCore`: EnableFastBoot, EnablePatches, EnableCheats, EnableWideScreenPatches,
///   EnableNoInterlacingPatches, EnableGameFixes, HostFs, BackupSavestate, ManuallySetRealTimeClock.
/// - `EmuCore/CPU/Recompiler`: EnableEE, EnableIOP, EnableVU0, EnableVU1, EnableFastmem (forced on with JIT,
///   forced off without it), EnableFastInterp, vu0Overflow, vu0ExtraOverflow, vu0SignOverflow, vu0Underflow,
///   vu1Overflow, vu1ExtraOverflow, vu1SignOverflow, vu1Underflow, fpuOverflow, fpuExtraOverflow, fpuFullMode.
/// - `EmuCore/Speedhacks`: vuFlagHack, vuThread (VUThreaded on its own thread when the interpreter is on),
///   vu1Instant, fastCDVD, IntcStat, WaitLoop. EECycleRate is an integer from -3 to 3. EECycleSkip is 0 to 3.
/// - `EmuCore/Gamefixes`: the PCSX2 gamefix names, e.g. EETimingHack, GoemonTlbHack, XgKickHack.
/// - `EmuCore/GS`: the PCSX2 GS names, e.g. `Renderer` (-1 Auto, 17 Metal, 13 Software, 11 Null),
///   `upscale_multiplier`, `deinterlace_mode`, `filter`, `TriFilter`, `accurate_blending_unit`,
///   `AspectRatio` / `FMVAspectRatioSwitch` (text: `Stretch`, `Auto 4:3/3:2`, `4:3`, `16:9`, `10:7`, `Off`).
/// - `Framerate`: `NominalScalar` is also written from the `speedMultiplier` property.
/// - `SPU2/Output`: `Backend` is `Cubeb` (RemoteIO). The host owns the AVAudioSession. `StandardVolume` and `FastForwardVolume` are integers, 0 to 100.
/// - `Achievements`: Enabled, ChallengeMode. Username and Token are held in memory for one game.
/// - `ARMSX2iOS/JIT` `ScriptProtocol`: `universal` (default on iOS 26 and later) or `legacy`.
/// - `Folders` `Bios` and `Filenames` `BIOS` are also written from `biosDirectory` and `biosFileName`.
- (void)setSettingValue:(nullable NSString *)value section:(NSString *)section key:(NSString *)key;

/// Writes many overrides at once. Keys are `section|key`. One live apply runs when a game is running.
- (void)setSettingValues:(NSDictionary<NSString *, NSString *> *)values;

/// `names` is the `Cheats/Enable` list. Named pnach groups apply only when listed here.
/// While a game is running, patches are reloaded on the CPU thread after the flag and the list are written.
- (void)applyCheatsEnabled:(BOOL)enabled names:(NSArray<NSString *> *)names;

/// Boot ELF CRC, matching the `XXXXXXXX.pnach` filename.
/// Returns 0 when the file cannot be opened. A running VM is not reopened; its current ELF CRC is returned instead.
- (uint32_t)gameCRCForPath:(NSString *)path;

// MARK: - State

@property (nonatomic, readonly) ARMSX2State state;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly, getter=isPaused) BOOL paused;

/// Copies the current game and achievement subsets for the in-game list.
- (nullable NSDictionary<NSString *, id> *)achievementSnapshot;

/// Structured rcheevos notifications delivered on the main queue.
@property (nonatomic, copy, nullable) void (^achievementEventHandler)(NSDictionary<NSString *, id> *event);

/// Called on the main queue for fatal and user-facing errors.
@property (nonatomic, copy, nullable) void (^errorHandler)(NSString *message);
/// Called on the main queue whenever `state` changes.
@property (nonatomic, copy, nullable) void (^stateHandler)(ARMSX2State state);

// MARK: - Lifecycle

/// Boots `path` asynchronously. Returns NO if a VM is already running or the configuration is invalid.
- (BOOL)startWithGamePath:(NSString *)path view:(ARMSX2MetalView *)view error:(NSError **)error;
/// Shuts the VM down and waits for the emulation thread to finish it.
- (void)stop;
- (void)pause;
- (void)resume;
- (void)reset;

// MARK: - Save states

/// Writes a save state and blocks until it is on disk.
- (BOOL)saveStateToPath:(NSString *)path;
/// Loads a save state and blocks until the VM has restored it.
- (BOOL)loadStateFromPath:(NSString *)path;

// MARK: - Input

- (void)setButton:(ARMSX2Button)button pressed:(BOOL)pressed port:(NSInteger)port;
/// Axis values range from -1 to 1. Positive y is up.
- (void)setLeftStickX:(float)x y:(float)y port:(NSInteger)port;
- (void)setRightStickX:(float)x y:(float)y port:(NSInteger)port;

// MARK: - Audio / speed

@property (nonatomic, getter=isMuted) BOOL muted;
/// Emulation speed multiplier. 1 = normal speed.
@property (nonatomic) float speedMultiplier;

@end

NS_ASSUME_NONNULL_END
