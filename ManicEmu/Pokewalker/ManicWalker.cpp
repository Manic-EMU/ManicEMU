// SPDX-License-Identifier: AGPL-3.0-or-later
#include "ManicWalker.h"
#include "WalkerDevice.h"
#include <chrono>
#include <mutex>
#include <cstring>
#include <cstdlib>
#include <cstdio>
#include <ctime>
using namespace pokewalker;

static s64 ticks() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

struct ManicWalker {
    VirtualPokewalker model;
    WalkerDevice lcd;
    uint32_t code;
    s64 written = 0, packet = 0;
    int event = 0;
    bool pending = false;

    explicit ManicWalker(uint32_t game):lcd(model, []{return arc4random();}, []{
        time_t t = time(nullptr);
        tm local{};
        localtime_r(&t, &local);
        return local.tm_hour * 60 + local.tm_min;
    }),code(game) {}
    bool busy() const {return pending || model.SessionActive();}
};

// The core thread never waits for SwiftUI or WatchConnectivity.
static std::mutex gate;
static ManicWalker *current;
static uint32_t cartCode;
static bool requested;
#define LOCK std::lock_guard<std::mutex> guard(gate)
ManicWalker *MWOpen(const char *path, uint32_t gameCode) {
    auto d = new ManicWalker(gameCode);
    std::string error;
#if defined(MANIC_WALKER_TRACE)
    d->model.SetLogger([](const std::string& msg){
        if (msg.find("EEPROM") == std::string::npos) fprintf(stderr,"[Walker] %s\n",msg.c_str());
    });
#endif
    if (!d->model.Open(path, &error)) {
        fprintf(stderr,"[Walker] %s\n",error.c_str());
        delete d;
        return nullptr;
    }
    d->model.SetGame(gameCode);
    d->lcd.Reset(ticks());
    return d;
}
void MWClose(ManicWalker *d) {
    LOCK;
    if (current == d) current = nullptr;
    delete d;
}
void MWBind(ManicWalker *d) {
    LOCK;
    current = d;
    requested = false;
}
bool MWDetachIfIdle(ManicWalker *d) {
    LOCK;
    if (!d || d->busy()) return false;
    if (current == d) current = nullptr;
    return true;
}
bool MWBusy(ManicWalker *d) {
    LOCK;
    return d && d->busy();
}
int MWEvent(ManicWalker *d) {
    LOCK;
    if (!d) { bool value = requested; requested = false; return value ? 9 : 0; }
    int e = d->event;
    d->event = 0;
    return e;
}
char *MWStatus(ManicWalker *d) {
    LOCK;
    if (!d) return nullptr;
    auto json = d->model.StatusJson();
    return strdup(json.c_str());
}
bool MWSteps(ManicWalker *d, uint32_t count, int daysAgo) {
    LOCK;
    return d && !d->busy() && d->model.AddSteps(count,daysAgo,nullptr);
}
bool MWReset(ManicWalker *d) {
    LOCK;
    if (!d || d->busy() || !d->model.ResetToFactory(nullptr)) return false;
    d->lcd.Reset(ticks());
    return true;
}
int MWFrame(ManicWalker *d, uint8_t *pixels) {
    LOCK;
    if (!d) return 0;
    d->lcd.Update(ticks());
    memcpy(pixels, d->lcd.Frame().data(), WalkerDevice::Width * WalkerDevice::Height);
    return int(d->lcd.TakeSound()) | (int(d->lcd.Volume()) << 8) | (d->lcd.Shade()<<12) |
        (strcmp(d->lcd.ScreenName(),"connect") == 0 ? 128 : 0);
}
void MWPress(ManicWalker *d, int button, int y) {
    LOCK;
    if (!d || d->busy()) return;
    if (y >= 0) d->lcd.Touch(button,y,ticks());
    else if (button < 0) d->lcd.Reset(ticks());
    else if (button < 3) d->lcd.Press(WalkerDevice::Button(button),ticks());
}

int MWExchange(int event, uint8_t *data, int count) {
    LOCK;
    if (event == 3) cartCode = uint32_t(count);
    auto d = current;
    if (!d || cartCode != d->code) {
        if (event == 1) requested = true;
        return 0;
    }
    auto& m = d->model;
    switch (event) {
    case 1:
        if (m.SessionActive()) d->packet = ticks();
        return m.OnGamePoll(data, count);
    case 2:
        d->packet = ticks();
        m.OnGameSend(data,count);
        if (m.SessionActive() && !d->pending) {
            d->pending = true;
            d->written = 0;
            d->event = 1;
        }
        break;
    case 4:
        if (d->pending) d->written = ticks();
        break;
    case 7:
        if (d->pending && d->written && !m.SessionActive() && ticks()-d->written > 650) return 1;
        if (d->pending && ticks()-d->packet > 45000 && !d->written) {
            m.OnCartReset();
            d->pending = false;
            d->event = 5;
        }
        break;
    case 8:
        if (d->pending) {
            m.OnGameSave(false);
            d->pending = false;
            d->event = 8;
            d->lcd.Reset(ticks());
        }
        break;
    case 3: case 5: case 6:
        m.OnCartReset();
        if (d->pending || event == 5) d->event = 5;
        d->pending = false;
        if (event == 6) current = nullptr;
        break;
    case 10: return d->busy();
    }
    return 0;
}
