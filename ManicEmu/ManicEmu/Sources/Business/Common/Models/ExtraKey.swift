//
//  ExtraKey.swift
//  ManicEmu
//
//  Created by Daiuno on 2025/7/16.
//  Copyright © 2025 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

enum ExtraKey: String {
    case ndsSystemMode
    case wfc
    case isAnalog
    case rdpPlugin
    case deadZone
    case psxRenderer
    case achievementsUser
    case localAchievementsEnabled
    case localHardcore
    case enableAchievements
    case achievementsHardcore
    case saveStateCore
    case ps2DiscName
    case rumble
    case gameSortType
    case gameSortOrder
    case achievementsProgress
    case alwaysShowProgress
    case cheevosSubsetId
    case tvStandard
    case snesVRAM
    case airPlayScaling
    case airPlayLayout
    case pspRenderer
    case globalAchievements
    case globalHardcore
    case microphone
    case pspTexture
    case manualPage
    case manualFileName
    case manualScaleFactor
    case manulDestination
    case nesPalette
    case triggerProID
    case forceFullSkin
    case enableManufacturerFilter
    case PSPGameCode
    case dolphinGameID
    case cheatSort
    case flexBackground
    case shaderConfig
    case tvType
    case leftDifficulty
    case rightDifficulty
    case pspConfig
    case screenScaling
    case j2meScreenSize
    case j2meScreenRotate
    case coreConfigs
    case skinSoundEffects
    case biosName
    case pretendoConfig
    case identifier
    case regions
    case isArticBaseHomeMenu
    case isPSPPBPGame
    case pspPBPGamePath
    case gameTypeCategory
    case globalCoreConfigs
    case manufacturerOrder
    case emulationAccuracy
    case gamehackingBookMark
    case steamGridDBAPIKey
    case landscapeListStyle
    case landscapeCarouselEnabled
    case landscapeShaderToy
    case landscapeBackgroundMusic
    case landscapeSoundEffects
    /// Sound pack for the RetroAchievements game-summary cue. Empty string turns it off.
    case achievementsInfoSound
    /// Sound pack for a single achievement unlock. Empty string turns it off.
    case achievementsUnlockSound
    /// Sound pack for a leaderboard submission. Empty string turns it off.
    case achievementsSubmitSound
    case gameMetadata
    case hasQueryMetadata
    case hideGameRating
    case rewind
    case nickname
    case joinDate
    case symbianFirmwareCode
    case symbianFirmwareModel
    case symbianOSVer
    case ngageFiles
    case symbianPackages
    case wiiController
    case dolphinManicInterpreter
    case autoEnableJITOnLaunch
    case slowMotionSpeed
    case iCloudSyncROM
    case iCloudSyncROMPlatforms
    /// Restrict ROM transfers to Wi-Fi. Saves and other small data ignore this.
    case iCloudSyncROMWiFiOnly
    /// Largest ROM, in bytes, allowed to reach iCloud Drive. 0 means no limit.
    case iCloudSyncROMSizeLimit
    case wswanRotation
    case wswanPalette
    case arcadeType//naomi=1 atomiswave=2 segasp=3
    /// Game that launches a third-party emulator via a custom URL scheme.
    case isUrlGame
    /// Launch URL for `isUrlGame`. Game.id is an MD5 of this string so CreamAsset filenames stay valid.
    case urlGameURL
    /// JSON recipe mapping FLASHSkinButton raw values to FLASHKey (KeyboardEvent.code) values.
    case skinButtonBinding
    /// RomM ROM id for a game imported from that service.
    case rommRomId
    /// ImportService.id of the RomM instance that imported the game.
    case rommServiceId
    /// Play-time milliseconds already pushed to RomM; only the local delta is sent next time.
    case rommPlayDurationPushed
#if SIDE_LOAD
    case rommAutoSync
#endif
    /// `GameOption.DualScreenSize` raw value. Missing means medium.
    case dualScreenSize
    /// `GameOption.DualScreenCorner` raw value. Missing means bottom right.
    case dualScreenPosition
    /// tvOS only. Hides the controller skin while playing this game.
    case tvHideSkin
    /// tvOS only. `GameOption.AirPlayScaling` raw value used when `tvHideSkin` is on. Missing means core provided.
    case tvScaling
    /// tvOS only. `GameOption.AirPlayLayout` raw value for NDS and 3DS when `tvHideSkin` is on. Missing means embedded bottom right.
    case tvLayout
    case playOnWatch
    case hideVMUHome
    //Used to mark whether a PS2 game was imported from ARMSX2
    case isExternalPS2
    case isExternalWiiU
    case folderROM
    /// Title ID of an installed PS Vita app.
    case psvTitleID
    case psvInstallation
    /// When true, touches on the PSV game picture go to the rear touchpad.
    case psvEnableRearTouch
    case psvSimulatePSNSignIn
    case figureSlots
    /// TV Controller platform and skin IDs by platform and orientation.
    case tvControllerSkins
}
