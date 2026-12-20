#pragma once
#ifdef __APPLE__
#include <TargetConditionals.h>
#if TARGET_OS_IOS && !TARGET_OS_TV
#define MANIC_WALKER_CART 1
#include <stdint.h>

// One instance per loaded DS core. SPI packet boundaries follow chip select.
struct WalkerCart {
    using Exchange = int (*)(int, unsigned char*, int);
    Exchange exchange = nullptr;
    unsigned char bytes[255] = {};
    unsigned length = 0;
    unsigned position = 0;
    unsigned command = 0;
    bool enabled = false;

    template<typename Environment> void attach(Environment env) {
        *this = WalkerCart();
        if (env) env(0x504B0001u, &exchange);
    }
    void select(uint32_t code) {
        position = length = command = 0;
        enabled = exchange && ((code & 0xffffff) == 0x4b5049 || (code & 0xffffff) == 0x475049);
        if (enabled) exchange(3, nullptr, int(code));
    }
    void notify(int event) {
        if (enabled) exchange(event, nullptr, 0);
    }
    unsigned char transfer(unsigned cmd, unsigned char value, unsigned pos) {
        if (!enabled || !pos) return 0;
        if (cmd == 1) {
            if (pos == 1) {
                int count = exchange(1, bytes, sizeof(bytes));
                length = count > 0 && count <= 255 ? unsigned(count) : 0;
                return (unsigned char)length;
            }
            return pos - 2 < length ? bytes[pos - 2] : 0;
        }
        if (cmd == 2 && pos <= sizeof(bytes)) bytes[pos - 1] = value;
        return 0;
    }
    void finish(unsigned cmd, unsigned count) {
        if (enabled && cmd == 2 && count && count <= sizeof(bytes)) exchange(2, bytes, int(count));
        length = position = command = 0;
    }
};
extern WalkerCart manicCart;
#endif
#endif
