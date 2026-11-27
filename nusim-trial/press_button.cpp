// Presses a K1 button for B-Human on rt/button_even2: press_button <button> <event>...
// Buttons: 0 F1, 1 stand, 2 walk. Events: 0 PRESS_DOWN, 1 PRESS_UP, 5 LONG_PRESS_START; s<ms> waits.
#include <booster/idl/b1/ButtonEvent.h>
#include <booster/robot/channel/channel_factory.hpp>
#include <booster/robot/channel/channel_publisher.hpp>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <thread>

int main(int argc, char** argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s <button> <event>...\n", argv[0]);
        return 1;
    }
    booster::robot::ChannelFactory::Instance()->Init(0);
    booster::robot::ChannelPublisher<booster_interface::msg::ButtonEventMsg> publisher("rt/button_even2");
    publisher.InitChannel();
    std::this_thread::sleep_for(std::chrono::seconds(2));  // discovery
    booster_interface::msg::ButtonEventMsg msg;
    msg.button(std::atoi(argv[1]));
    for (int i = 2; i < argc; ++i) {
        if (argv[i][0] == 's') {
            std::this_thread::sleep_for(std::chrono::milliseconds(std::atoi(argv[i] + 1)));
            continue;
        }
        msg.event(static_cast<booster_interface::msg::ButtonEventType>(std::atoi(argv[i])));
        std::printf("button %s event %s: %s\n", argv[1], argv[i], publisher.Write(&msg) ? "sent" : "failed");
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
    }
    publisher.CloseChannel();
}
