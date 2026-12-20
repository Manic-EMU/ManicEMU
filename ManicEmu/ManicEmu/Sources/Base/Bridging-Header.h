//
//  Bridging-Header.h
//  ManicEmu
//
//  Created by Aoshuang Lee on 2024/12/25.
//  Copyright © 2024 Manic EMU. All rights reserved.
//
// SPDX-License-Identifier: AGPL-3.0-or-later

#import <Libretro/LibretroCore.h>
#import <Libretro/MetalToyView.h>
#import "ShadowLabel.h"
#if TARGET_OS_IOS && !TARGET_OS_TV
#import "../../../Pokewalker/ManicWalker.h"
#endif

