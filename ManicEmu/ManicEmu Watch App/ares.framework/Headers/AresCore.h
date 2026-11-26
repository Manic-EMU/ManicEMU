#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Static ares core for watchOS. Call every method on one thread.
/// Only one AresCore may be loaded at a time; the emulator cores are process-wide.
FOUNDATION_EXPORT NSErrorDomain const AresCoreErrorDomain;

typedef NS_ERROR_ENUM(AresCoreErrorDomain, AresCoreError) {
    AresCoreErrorNotLoaded = 1,
    AresCoreErrorROM = 2,
    AresCoreErrorFirmware = 3,
    AresCoreErrorDatabase = 4,
    AresCoreErrorState = 5,
    AresCoreErrorInternal = 6,
};

typedef NS_ENUM(NSInteger, AresSystem) {
    AresSystemGameBoy = 2,
    AresSystemGameBoyColor = 3,
    AresSystemGameBoyAdvance = 4,
    AresSystemSNES = 5,
    AresSystemNES = 6,
    AresSystemSG1000 = 7,
    AresSystemMasterSystem = 8,
    AresSystemMegaDrive = 9,
    AresSystemGameGear = 10,
    AresSystemNeoGeoPocket = 11,
    AresSystemNeoGeoPocketColor = 12,
    AresSystemFamicomDiskSystem = 13,
};

/// Automatic reads a single region from the ROM header and otherwise uses NTSC-U.
typedef NS_ENUM(NSInteger, AresRegion) {
    AresRegionAutomatic = 0,
    AresRegionNTSCU,
    AresRegionNTSCJ,
    AresRegionPAL,
};

/// CPU post-process. watchOS has no Metal, so these run on the framebuffer.
typedef NS_ENUM(NSInteger, AresShader) {
    AresShaderNone = 0,
    AresShaderLCD,
    AresShaderScanline,
};

/// Unified pad. Face buttons follow the console:
/// A is east (GB/GBA/SNES A, Master System 2), B is south
/// (GB/GBA/SNES B, Mega Drive B, Master System 1), Y is west (SNES Y, Mega Drive A),
/// X is north (SNES X), C is Mega Drive C. Neo Geo Pocket A and B use those names.
typedef NS_OPTIONS(uint32_t, AresButton) {
    AresButtonUp = 1u << 0,
    AresButtonDown = 1u << 1,
    AresButtonLeft = 1u << 2,
    AresButtonRight = 1u << 3,
    AresButtonA = 1u << 4,
    AresButtonB = 1u << 5,
    AresButtonX = 1u << 6,
    AresButtonY = 1u << 7,
    AresButtonL = 1u << 8,
    AresButtonR = 1u << 9,
    AresButtonSelect = 1u << 10,
    AresButtonStart = 1u << 11,
    AresButtonC = 1u << 12,
    AresButtonZ = 1u << 13,
};

@class AresCore;

@protocol AresCoreDelegate <NSObject>
@optional
/// RGBA8888, top to bottom. The pointer is valid only for this call.
- (void)aresCore:(AresCore *)core
    didRenderFrame:(const uint8_t *)rgba
             width:(NSInteger)width
            height:(NSInteger)height
             pitch:(NSInteger)pitch;

/// Interleaved stereo int16. `frames` is the number of sample pairs, delivered once per
/// emulated frame on the `runFrame` thread. The pointer is valid only for this call. Sample rate is 48000.
- (void)aresCore:(AresCore *)core
    didRenderAudio:(const int16_t *)interleavedStereo
            frames:(NSInteger)frames
        sampleRate:(double)sampleRate;
@end

__attribute__((visibility("default")))
@interface AresCore : NSObject

@property (class, nonatomic, readonly) NSString *interfaceVersion;

@property (nonatomic, weak, nullable) id<AresCoreDelegate> delegate;

/// Emulated frames per `runFrame` call. 1 is normal speed. Clamped to 1...8.
/// Audio is delivered only at 1x.
@property (nonatomic) NSInteger fastForwardRate;

/// Keep a short history of states and step back with `rewind`.
@property (nonatomic) BOOL rewindEnabled;

@property (nonatomic) BOOL paused;
@property (nonatomic) BOOL muted;
@property (nonatomic) AresShader shader;

/// Applied the next time a ROM is loaded.
@property (nonatomic) AresRegion region;

@property (nonatomic, readonly, getter=isLoaded) BOOL loaded;
@property (nonatomic, readonly) NSInteger frameWidth;
@property (nonatomic, readonly) NSInteger frameHeight;
@property (nonatomic, readonly) double audioSampleRate;

/// Battery files use Manic EMU suffixes: .sav (GB/GBC), .srm (NES/SNES/SG-1000/
/// Master System/Mega Drive/Game Gear), .flash (Neo Geo Pocket).
/// Older ares suffixes are still read. Neo Geo Pocket needs ngp_bios.bin or ngpc_bios.bin.
/// Famicom Disk System needs disksys.rom. Nestopia's .sav is a UPS patch of the disk, applied on load and written back on save.
/// Game Boy and Game Boy Color use gb_bios.bin and gbc_bios.bin when those files are present.
/// Master System and Game Gear BIOS files are optional.
/// Game Boy Advance is not loaded through this core.
- (BOOL)loadROMAtURL:(NSURL *)url
              system:(AresSystem)system
  firmwareDirectory:(nullable NSURL *)firmwareDirectory
               error:(NSError * _Nullable * _Nullable)error;

- (BOOL)runFrame:(NSError * _Nullable * _Nullable)error;

/// Replaces the whole mask for that player. Player 0 is the built-in pad or port 1.
- (void)setButtons:(AresButton)buttons player:(NSInteger)player;
- (AresButton)buttonsForPlayer:(NSInteger)player;

- (BOOL)rewind;

- (nullable NSData *)saveState;
- (BOOL)loadState:(NSData *)state error:(NSError * _Nullable * _Nullable)error;

/// Writes the on-disk battery file next to the ROM.
- (BOOL)saveSRAM;

/// Sides of a loaded Famicom disk, excluding Ejected. Empty for every other system.
- (NSArray<NSString *> *)diskSides;
- (nullable NSString *)currentDiskSide;
- (void)setDiskSide:(NSString *)side;

- (void)reset;

/// Saves the battery, then unloads the core.
- (void)exit;

- (nullable NSData *)screenshotRGBAWithWidth:(nullable NSInteger *)width
                                      height:(nullable NSInteger *)height
                                       pitch:(nullable NSInteger *)pitch;
- (nullable NSData *)screenshotPNG;

@end

NS_ASSUME_NONNULL_END
