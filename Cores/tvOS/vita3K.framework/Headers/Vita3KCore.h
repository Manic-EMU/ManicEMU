// Vita3K emulator project
// Copyright (C) 2026 Manic EMU team
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License along
// with this program; if not, write to the Free Software Foundation, Inc.,
// 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// PS Vita buttons. L1/R1 are the Vita's L/R. L2/R2/L3/R3 only reach games in PS TV mode.
typedef NS_ENUM(NSInteger, Vita3KButton) {
    Vita3KButtonUp = 0,
    Vita3KButtonRight,
    Vita3KButtonDown,
    Vita3KButtonLeft,
    Vita3KButtonTriangle,
    Vita3KButtonCircle,
    Vita3KButtonCross,
    Vita3KButtonSquare,
    Vita3KButtonSelect,
    Vita3KButtonStart,
    Vita3KButtonL1,
    Vita3KButtonR1,
    Vita3KButtonL2,
    Vita3KButtonR2,
    Vita3KButtonL3,
    Vita3KButtonR3,
    Vita3KButtonPS,
};

typedef NS_ENUM(NSInteger, Vita3KState) {
    Vita3KStateStopped = 0,
    Vita3KStateStarting,
    Vita3KStateRunning,
    Vita3KStatePaused,
    Vita3KStateStopping,
};

/// How guest ARM code runs.
typedef NS_ENUM(NSInteger, Vita3KCPUBackend) {
    /// Threaded interpreter over Dynarmic's IR. Needs no executable memory. The default.
    Vita3KCPUBackendInterpreter = 0,
    /// Dynarmic JIT. Needs JIT (a debugger such as StikDebug attached, see `prepareJIT`).
    Vita3KCPUBackendJIT = 1,
};

typedef NS_ENUM(NSInteger, Vita3KTrophyGrade) {
    Vita3KTrophyGradeUnknown = 0,
    Vita3KTrophyGradePlatinum,
    Vita3KTrophyGradeGold,
    Vita3KTrophyGradeSilver,
    Vita3KTrophyGradeBronze,
};

typedef NS_ENUM(NSInteger, Vita3KTouchPhase) {
    Vita3KTouchPhaseBegan = 0,
    Vita3KTouchPhaseMoved,
    Vita3KTouchPhaseEnded,
    Vita3KTouchPhaseCancelled,
};

// The core builds with hidden visibility; public classes must opt back in to be exported.
#define VITA3K_EXPORT __attribute__((visibility("default")))

/// CAMetalLayer-backed view the game renders into. Its pixel size is forwarded to the renderer on layout.
VITA3K_EXPORT
@interface Vita3KMetalView : UIView
@end

/// An installed game or app.
VITA3K_EXPORT
@interface Vita3KApp : NSObject
@property (nonatomic, readonly, copy) NSString *titleID;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *shortTitle;
/// param.sfo category, e.g. `gd` (game), `gp` (patch).
@property (nonatomic, readonly, copy) NSString *category;
@property (nonatomic, readonly, copy) NSString *version;
@property (nonatomic, readonly, copy) NSString *contentID;
/// Folder name under ux0:app. Pass it (or `titleID`) to `startWithTitleID:view:error:`.
@property (nonatomic, readonly, copy) NSString *appPath;
/// icon0.png inside the Vita file system, or nil.
@property (nonatomic, readonly, copy, nullable) NSString *iconPath;
@end

/// One trophy in a game's set.
VITA3K_EXPORT
@interface Vita3KTrophy : NSObject
@property (nonatomic, readonly) NSInteger trophyID;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy) NSString *detail;
@property (nonatomic, readonly) Vita3KTrophyGrade grade;
/// YES after the game has unlocked it.
@property (nonatomic, readonly, getter=isUnlocked) BOOL unlocked;
/// The trophy's PNG, or nil when the icon file is missing.
@property (nonatomic, readonly, copy, nullable) NSData *icon;
@end

/// One trophy set (an NP communication id). A game can have several: the base set and add-on sets.
VITA3K_EXPORT
@interface Vita3KTrophyCollection : NSObject
/// NP communication id, e.g. `NPWR01234_00`.
@property (nonatomic, readonly, copy) NSString *communicationID;
@property (nonatomic, readonly, copy) NSString *titleID;
/// Name stored in the trophy set. It can differ from the installed app's title.
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly) NSInteger totalCount;
@property (nonatomic, readonly) NSInteger unlockedCount;
/// How many unlocked trophies are of each grade. Hidden trophies count once they are unlocked.
@property (nonatomic, readonly) NSInteger platinumUnlockedCount;
@property (nonatomic, readonly) NSInteger goldUnlockedCount;
@property (nonatomic, readonly) NSInteger silverUnlockedCount;
@property (nonatomic, readonly) NSInteger bronzeUnlockedCount;
@property (nonatomic, readonly, copy) NSArray<Vita3KTrophy *> *trophies;
@end

FOUNDATION_EXPORT NSErrorDomain const Vita3KErrorDomain;

VITA3K_EXPORT
@interface Vita3KCore : NSObject

@property (class, nonatomic, readonly) Vita3KCore *sharedInstance NS_SWIFT_NAME(shared);

// MARK: - Setup

/// Root for config.yml, vita3k.log, caches and the Vita file system (`<dataDirectory>/vita`).
/// Set it before `setupWithError:`. Changing it after setup has no effect.
@property (nonatomic, copy) NSString *dataDirectory;
/// Loads config, logging, the apps list and the user. Idempotent; called by the methods below when needed.
- (BOOL)setupWithError:(NSError **)error;
@property (nonatomic, readonly, getter=isSetUp) BOOL setUp;
@property (nonatomic, readonly, nullable) NSString *logPath;
/// Core log lines (info and above) reach the console only while this is YES. The default is NO:
/// nothing is formatted or written, which keeps the game thread off the logger.
@property (nonatomic) BOOL enableLog;
/// The emulated memory card and system partitions (ux0, os0, vs0, ...).
@property (nonatomic, readonly, nullable) NSString *vitaFileSystemPath;

// MARK: - CPU (applies to the next start)

/// Defaults to the interpreter. Falling back to JIT needs `jitAvailable`.
@property (nonatomic) Vita3KCPUBackend cpuBackend;
@property (nonatomic, readonly) BOOL interpreterAvailable;
/// Whether this process may create executable memory right now (a debugger is attached).
@property (nonatomic, readonly) BOOL jitAvailable;
/// iOS 26+: prepares the JIT code caches through the attached debugger's script. Call early, while it is attached.
- (BOOL)prepareJIT;
/// Floating-point shortcuts (NaN handling, FPCR) on both backends. Faster, almost always invisible. Off by default.
@property (nonatomic) BOOL fastCPU;
/// Exact floating point and no IR optimisations on both backends. Slower; for games that need it. Off by default.
@property (nonatomic) BOOL accurateCPU;

// MARK: - Settings

/// Sets a config.yml option and saves the file. Returns NO for an unknown key or a bad value.
///
/// `key` is the YAML name desktop Vita3K uses, `value` is text. Bools accept true/false/yes/no/on/off/1/0;
/// lists are comma separated. Options that a game reads at boot apply from the next start; those that the
/// running game reads every frame (resolution excepted) apply at once.
/// Common keys: `resolution-multiplier` (float, 1 = 960x544), `screen-filter` (Nearest, Bilinear, Bicubic,
/// FXAA, FSR), `v-sync`, `anisotropic-filtering` (1, 2, 4, 8, 16), `memory-mapping` (disabled, double-buffer,
/// page-table), `disable-surface-sync`, `async-pipeline-compilation`, `shader-cache`, `texture-cache`,
/// `high-accuracy`, `fps-hack`, `stretch_the_display_area`, `widescreen_hack`, `cpu-opt`, `ngs-enable`,
/// `pstv-mode`, `turbo-mode`, `sys-lang`, `sys-button` (0 circle, 1 cross), `modules-mode`, `lle-modules`,
/// `audio-volume` (0-100), `performance-overlay`.
/// Framework keys (not saved): `native-pvrtc` and `vertex-realign` (bools, on by default).
- (BOOL)setSettingValue:(NSString *)value forKey:(NSString *)key;
/// Writes many options and saves once. Returns NO if any key or value was rejected (the others still apply).
- (BOOL)setSettingValues:(NSDictionary<NSString *, NSString *> *)values;
- (nullable NSString *)settingValueForKey:(NSString *)key;
@property (nonatomic, readonly) NSArray<NSString *> *settingKeys;

// MARK: - Content

/// The PS Vita firmware (PSVUPDAT.PUP) is installed. Most games need it.
@property (nonatomic, readonly) BOOL firmwareInstalled;
/// The font package (PSP2UPDAT.PUP) is installed.
@property (nonatomic, readonly) BOOL fontPackageInstalled;
/// YES when a .pkg already has a license (a .zrif beside it, or one in ux0) or the package is a theme.
- (BOOL)packageHasLicenseAtPath:(NSString *)path;
/// Copies a work.bin or .rif into ux0/license so the following install can decrypt. Blocking: call it off the main thread.
- (BOOL)installLicenseAtPath:(NSString *)path error:(NSError **)error;
/// Installs a firmware .PUP, a .vpk/.zip/.vci archive or a .pkg (with its zRIF; nil looks for `<name>.zrif`
/// next to the package, then an existing license). Blocking: call it off the main thread.
/// Returns the apps it installed or updated (empty for firmware), or nil with `error` set.
- (nullable NSArray<Vita3KApp *> *)installFileAtPath:(NSString *)path
                                                 zRIF:(nullable NSString *)zRIF
                                             progress:(nullable void (^)(float progress))progress
                                                error:(NSError **)error;
@property (nonatomic, readonly) NSArray<Vita3KApp *> *installedApps;
/// Rescans ux0:app, e.g. after copying games into the Vita file system by hand.
- (void)refreshInstalledApps;
- (BOOL)deleteAppWithTitleID:(NSString *)titleID;
/// Trophy sets for an installed game. `titleID` is its title ID or `appPath`.
/// Empty until that game has been started once: the set is written the first time the game opens trophies.
- (NSArray<Vita3KTrophyCollection *> *)trophyCollectionsForTitleID:(NSString *)titleID;

// MARK: - State

@property (nonatomic, readonly) Vita3KState state;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly, getter=isPaused) BOOL paused;
@property (nonatomic, readonly, nullable) NSString *runningTitleID;
/// Frames the game presented in the last second.
@property (nonatomic, readonly) NSUInteger fps;
/// The game image inside the view, normalized to 0..1 (letterboxing makes it smaller than the view).
@property (nonatomic, readonly) CGRect gameViewport;

/// Called on the main queue for fatal and user-facing errors.
@property (nonatomic, copy, nullable) void (^errorHandler)(NSString *message);
/// Called on the main queue whenever `state` changes.
@property (nonatomic, copy, nullable) void (^stateHandler)(Vita3KState state);
/// Called on the main queue when a game opens (YES) or closes (NO) its text input. Answer with the IME methods.
@property (nonatomic, copy, nullable) void (^imeHandler)(BOOL active);
/// Called on the main queue when the game unlocks a trophy. `icon` is the trophy's PNG data, if any.
@property (nonatomic, copy, nullable) void (^trophyHandler)(NSString *name, NSString *detail, Vita3KTrophyGrade grade, NSData *_Nullable icon);

// MARK: - Lifecycle

/// Boots an installed app asynchronously. `titleID` is its title ID or `appPath`.
/// Returns NO if a game is already running, the app is missing or setup failed.
- (BOOL)startWithTitleID:(NSString *)titleID view:(Vita3KMetalView *)view error:(NSError **)error;
/// Stops the game and waits for its threads to exit.
- (void)stop;
- (void)pause;
- (void)resume;

// MARK: - Input

- (void)setButton:(Vita3KButton)button pressed:(BOOL)pressed;
/// Axis values range from -1 to 1. Positive y is up.
- (void)setLeftStickX:(float)x y:(float)y;
- (void)setRightStickX:(float)x y:(float)y;
/// `point` is in the view's coordinate space (points). `identifier` must stay the same for one finger.
/// `rear` sends the touch to the rear touchpad.
- (void)touchWithPhase:(Vita3KTouchPhase)phase identifier:(NSUInteger)identifier point:(CGPoint)point inView:(UIView *)view rear:(BOOL)rear;
/// `x`/`y` normalized to the game view (0..1, letterbox included).
- (void)touchWithPhase:(Vita3KTouchPhase)phase identifier:(NSUInteger)identifier normalizedX:(float)x y:(float)y rear:(BOOL)rear;
/// Device orientation for motion input: 0, 90, 180 or 270 degrees from the natural orientation.
- (void)setDisplayRotation:(NSInteger)degrees;

// MARK: - Text input (sceIme / sceImeDialog)

@property (nonatomic, readonly, getter=isIMEActive) BOOL imeActive;
- (void)imeInsertText:(NSString *)text;
- (void)imeDeleteBackward;
- (void)imeSubmit;
- (void)imeCancel;

// MARK: - Audio / system

@property (nonatomic, getter=isMuted) BOOL muted;
/// 0 to 1.
@property (nonatomic) float volume;
/// Runs game threads one QoS class lower and steps down when the phone gets warm. Off by default.
@property (nonatomic) BOOL keepCool;
/// Writes the shader and pipeline caches compiled so far (also done automatically when the app leaves the screen).
- (void)saveCaches;

@end

NS_ASSUME_NONNULL_END
