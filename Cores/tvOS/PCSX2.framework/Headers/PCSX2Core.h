// SPDX-FileCopyrightText: 2002-2026 PCSX2 Dev Team
// SPDX-License-Identifier: GPL-3.0+

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// DualShock 2 buttons. Raw values match PCSX2's pad bind indices.
typedef NS_ENUM(NSInteger, PCSX2Button) {
    PCSX2ButtonUp = 0,
    PCSX2ButtonRight,
    PCSX2ButtonDown,
    PCSX2ButtonLeft,
    PCSX2ButtonTriangle,
    PCSX2ButtonCircle,
    PCSX2ButtonCross,
    PCSX2ButtonSquare,
    PCSX2ButtonSelect,
    PCSX2ButtonStart,
    PCSX2ButtonL1,
    PCSX2ButtonL2,
    PCSX2ButtonR1,
    PCSX2ButtonR2,
    PCSX2ButtonL3,
    PCSX2ButtonR3,
    /// The ANALOG button between the sticks. A press toggles digital and analog mode.
    /// The game can lock the mode; while locked, presses do not change it.
    PCSX2ButtonAnalog,
};

typedef NS_ENUM(NSInteger, PCSX2State) {
    PCSX2StateStopped = 0,
    PCSX2StateStarting,
    PCSX2StateRunning,
    PCSX2StatePaused,
    PCSX2StateStopping,
};

// The core builds with -fvisibility=hidden; public classes must opt back in to be exported.
#define PCSX2_EXPORT __attribute__((visibility("default")))

/// CAMetalLayer-backed view PCSX2 renders into. Size changes are forwarded to the GS automatically.
PCSX2_EXPORT
@interface PCSX2MetalView : UIView
@end

PCSX2_EXPORT
@interface PCSX2Core : NSObject

@property (class, nonatomic, readonly) PCSX2Core *sharedInstance NS_SWIFT_NAME(shared);

// MARK: - Configuration (read when a game starts)

/// Root for memory cards, save states, caches and settings.
@property (nonatomic, copy) NSString *dataDirectory;
/// Directory that contains the BIOS image.
@property (nonatomic, copy) NSString *biosDirectory;
/// BIOS image file name inside `biosDirectory`.
@property (nonatomic, copy) NSString *biosFileName;
/// Whether the process may create executable memory. Enables the VIF unpack and software rasterizer JITs when YES.
@property (nonatomic) BOOL jitAvailable;
/// Block-caching EE/VU interpreter fast paths (also allows MTVU with the VU1 interpreter). Defaults to YES.
@property (nonatomic) BOOL fastInterpreter;
/// Interpreter EE clock as a percentage of nominal, 25 to 100. 100 = default.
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
/// There is no whitelist. `section` and `key` are the same names desktop PCSX2 writes in its INI,
/// and `value` is always text. Bools accept `true`/`false`/`yes`/`no`/`on`/`off`/`1`/`0`
/// (case insensitive). Integers and floats are decimal text. A key this build does not read is stored and ignored.
/// Call it before `startWithGamePath:`. It is applied after the built-in defaults and the properties above, so it wins.
/// While a game is running or paused, the same call also writes the live settings and applies them on the CPU thread.
/// It is kept in memory only and is not written to disk.
///
/// The base configuration is not an INI file and is not bundled. On the first start the core fills an
/// in-memory layer from `VMManager::SetDefaultSettings` (upstream defaults), then replaces the iOS-specific
/// values (renderer Metal, recompilers off, fast interpreter on, MTVU when the device has at least 4 cores).
/// `<dataDirectory>/inis` is created empty and never loaded. The only INI files that are read, and only when
/// the app places them there, are `<dataDirectory>/gamesettings/<SERIAL>_<CRC>.ini` (or `<CRC>.ini`).
///
/// Properties already cover: `fastInterpreter` = `EmuCore/CPU/Recompiler` `EnableEEOpt`,
/// `eeCyclePercent` / `eeCycleRate` / `eeCycleSkip` = `EmuCore/Speedhacks`,
/// `upscaleMultiplier` = `EmuCore/GS` `upscale_multiplier`, `widescreenPatches` = `EmuCore` `EnableWideScreenPatches`.
///
/// Bool keys, unless noted:
/// - `EmuCore`: EnableFastBoot, EnableFastBootFastForward, EnablePatches, EnableCheats, EnableWideScreenPatches,
///   EnableNoInterlacingPatches, EnableGameFixes, HostFs, BackupSavestate, ManuallySetRealTimeClock.
///   `RtcYear` `RtcMonth` `RtcDay` `RtcHour` `RtcMinute` `RtcSecond` are integers, used when ManuallySetRealTimeClock is on.
/// - `EmuCore/CPU/Recompiler`: EnableEEOpt, EnableVUExactPipeline (YES falls back to the step VU1 interpreter),
///   vu0Overflow, vu0ExtraOverflow, vu0SignOverflow, vu0Underflow, vu1Overflow, vu1ExtraOverflow, vu1SignOverflow,
///   vu1Underflow, fpuOverflow, fpuExtraOverflow, fpuFullMode.
///   EnableEE, EnableIOP, EnableVU0, EnableVU1 and EnableFastmem stay off: this build has no EE/IOP/VU recompiler.
/// - `EmuCore/Speedhacks`: vuFlagHack, vuThread, vu1Instant, fastCDVD, IntcStat, WaitLoop.
///   EECycleRate is an integer from -3 to 3 (0 = default). EECycleSkip is an integer from 0 to 3.
///   EECyclePercent is an integer from 25 to 100.
/// - `EmuCore/Gamefixes`: VuAddSubHack, FpuMulHack, XgKickHack (forces the step VU1 interpreter), EETimingHack,
///   InstantDMAHack, SoftwareRendererFMVHack, SkipMPEGHack, OPHFlagHack, DMABusyHack, VIFFIFOHack, VIF1StallHack,
///   GIFFIFOHack, GoemonTlbHack, IbitHack, VUSyncHack, VUOverflowHack, BlitInternalFPSHack, FullVU0SyncHack.
/// - `EmuCore/GS` bools: VsyncEnable, IntegerScaling, SkipDuplicateFrames, hw_mipmap, fxaa, ShadeBoost, paltex,
///   mipmap, preload_frame_with_gs_data, UserHacks (master switch for the UserHacks_* keys),
///   LoadTextureReplacements, LoadTextureReplacementsAsync, PrecacheTextureReplacements.
///
/// Integer keys:
/// - `EmuCore/GS` `Renderer`: -1 Auto, 17 Metal, 13 Software, 11 Null. Direct3D, OpenGL and Vulkan are not built.
/// - `EmuCore/GS` `upscale_multiplier`: 1 = native. A float, so `2` and `1.5` are both valid.
/// - `EmuCore/GS` `deinterlace_mode`: 0 Automatic, 1 Off, 2 WeaveTFF, 3 WeaveBFF, 4 BobTFF, 5 BobBFF,
///   6 BlendTFF, 7 BlendBFF, 8 AdaptiveTFF, 9 AdaptiveBFF.
/// - `EmuCore/GS` `filter`: 0 Nearest, 1 Force bilinear, 2 PS2, 3 Force bilinear except sprites.
/// - `EmuCore/GS` `TriFilter`: -1 Automatic, 0 Off, 1 PS2, 2 Forced.
/// - `EmuCore/GS` `accurate_blending_unit`: 0 Minimum, 1 Basic, 2 Medium, 3 High, 4 Full, 5 Maximum.
/// - `EmuCore/GS` `dithering_ps2`: 0 Off, 1 Scaled, 2 Unscaled, 3 Force 32-bit. `MaxAnisotropy`: 0 Off, or 2, 4, 8, 16.
/// - `EmuCore/GS` `extrathreads`: software-renderer extra threads, 0 to 10. `OsdMessagesPos` and
///   `OsdPerformancePos`: 0 None, then TopLeft, TopCenter, TopRight, CenterLeft, Center, CenterRight,
///   BottomLeft, BottomCenter, BottomRight (1 through 9).
/// - `EmuCore/GS` `FramerateNTSC` and `FrameratePAL`: floats, 59.94 and 50 by default.
/// - `Framerate` `NominalScalar`, `TurboScalar`, `SlomoScalar`: speed multipliers. `TurboScalar` is also
///   written from the `speedMultiplier` property.
///
/// Named enums (the value is the text, not a number):
/// - `EmuCore/GS` `AspectRatio` and `FMVAspectRatioSwitch`: `Stretch`, `Auto 4:3/3:2`, `4:3`, `16:9`, `10:7`.
///   FMVAspectRatioSwitch also accepts `Off`.
/// - `SPU2/Output` `Backend`: `Cubeb`. `StandardVolume` and `FastForwardVolume` are integers, 0 to 200.
/// - `Pad1` and `Pad2` `Type`: `DualShock2` or `None`.
/// - `Folders` `Bios` and `Filenames` `BIOS` are also written from `biosDirectory` and `biosFileName`.
/// - `Achievements`: `Enabled`, `Username`, `Token` (moved into the in-memory secrets layer on start),
///   `ChallengeMode` (hardcore), `Notifications`, `LeaderboardNotifications`, `SoundEffects`.
- (void)setSettingValue:(nullable NSString *)value section:(NSString *)section key:(NSString *)key;

/// Writes many overrides at once. Keys are `section|key`. One live apply runs when a game is running.
- (void)setSettingValues:(NSDictionary<NSString *, NSString *> *)values;

/// `names` is the `Cheats/Enable` list. Named pnach groups apply only when listed here.
/// While a game is running, patches are reloaded on the CPU thread after the flag and the list are written.
- (void)applyCheatsEnabled:(BOOL)enabled names:(NSArray<NSString *> *)names;

/// Boot ELF CRC: XOR of the ELF's 32-bit words, matching the `XXXXXXXX.pnach` filename.
/// Returns 0 when the file cannot be opened. A running VM is not reopened; its current ELF CRC is returned instead.
- (uint32_t)gameCRCForPath:(NSString *)path;

// MARK: - State

@property (nonatomic, readonly) PCSX2State state;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly, getter=isPaused) BOOL paused;

/// Called on the main queue for fatal and user-facing errors.
@property (nonatomic, copy, nullable) void (^errorHandler)(NSString *message);
/// Called on the main queue whenever `state` changes.
@property (nonatomic, copy, nullable) void (^stateHandler)(PCSX2State state);

/// Called on the main queue for RetroAchievements events. `event[@"kind"]` is one of
/// `unlock`, `progressShow`, `progressHide`, `progressUpdate`, `challengeShow`, `challengeHide`,
/// `summary`, `completion`, `leaderboard`, `trackerShow`, `trackerHide`, `trackerUpdate`, `serverError`,
/// `hardcoreDisabled`.
/// Achievement payloads use `title`, `description`, `badgeName`, `measuredProgress`, `measuredPercent`,
/// `id`, `points`, `unlockTime`, `state`, `bucket`, `unlocked`, `rarity`, `rarityHardcore`, `type`,
/// `unlockedBadgeUrl`, `activeBadgeUrl`. Summary adds `badgeUrl`, `coreAchievementsNum`,
/// `unofficialAchievementsNum`, `unlockedAchievementsNum`, `unsupportedAchievementsNum`, `corePoints`,
/// `unlockedPoints`. Leaderboard uses `phase` (`started`, `failed`, `submitted`), `title`, `description`,
/// and `trackerValue` for a submission. Tracker uses `id`, `display`, `show`. Errors use `message`.
/// `hardcoreDisabled` has no extra fields.
@property (nonatomic, copy, nullable) void (^achievementEventHandler)(NSDictionary<NSString *, id> *event);

// MARK: - Lifecycle

/// Boots `path` asynchronously. Returns NO if a VM is already running or the configuration is invalid.
- (BOOL)startWithGamePath:(NSString *)path view:(PCSX2MetalView *)view error:(NSError **)error;
/// Shuts the VM down and waits for the emulation threads to exit.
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

- (void)setButton:(PCSX2Button)button pressed:(BOOL)pressed port:(NSInteger)port;
/// Axis values range from -1 to 1. Positive y is up.
- (void)setLeftStickX:(float)x y:(float)y port:(NSInteger)port;
- (void)setRightStickX:(float)x y:(float)y port:(NSInteger)port;

// MARK: - Audio / speed

@property (nonatomic, getter=isMuted) BOOL muted;
/// Emulation speed multiplier. 1 = normal speed.
@property (nonatomic) float speedMultiplier;

@end

NS_ASSUME_NONNULL_END

@interface PCSX2Core (ManicDisc)
/// Changes discs on the VM thread and reports the result on the main queue.
- (void)changeDiscAtPath:(NSString * _Nonnull)path completion:(void (^ _Nonnull)(BOOL))completion
    NS_SWIFT_NAME(changeDisc(atPath:completion:));
@end
