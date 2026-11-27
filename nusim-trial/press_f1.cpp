// Presses the K1's F1 button for B-Human: a long press on rt/button_even2, which is what starts its robot.
#include <booster/idl/b1/ButtonEvent.h>
#include <booster/robot/channel/channel_factory.hpp>
#include <booster/robot/channel/channel_publisher.hpp>
#include <chrono>
#include <cstdio>
#include <thread>

int main() {
    booster::robot::ChannelFactory::Instance()->Init(0);
    booster::robot::ChannelPublisher<booster_interface::msg::ButtonEventMsg> publisher("rt/button_even2");
    publisher.InitChannel();
    std::this_thread::sleep_for(std::chrono::seconds(2));  // discovery
    booster_interface::msg::ButtonEventMsg msg;
    msg.button(0);  // F1
    for (auto event : {booster_interface::msg::PRESS_DOWN, booster_interface::msg::LONG_PRESS_START}) {
        msg.event(event);
        std::printf("button 0 event %d: %s\n", int(event), publisher.Write(&msg) ? "sent" : "failed");
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
    }
    publisher.CloseChannel();
}
