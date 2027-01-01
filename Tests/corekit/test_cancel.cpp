#include "wc_core_c.h"
#include <atomic>
#include <chrono>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <thread>
#include <unistd.h>

int main(int argc, char** argv) {
    if(argc < 5) {
        std::cerr << "usage: test_cancel <ipa> <work> <out> <plan>\n";
        return 2;
    }
    std::string input=argv[1], work=argv[2], out=argv[3], planPath=argv[4];
    std::ifstream pf(planPath);
    std::string plan((std::istreambuf_iterator<char>(pf)), std::istreambuf_iterator<char>());
    if(plan.empty()) { std::cerr << "cannot read plan\n"; return 2; }
    std::thread stopper([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
        wc_cancel_current_conversion();
    });
    stopper.detach();

    char* result = wc_run_plan(input.c_str(), work.c_str(), out.c_str(),
                                plan.c_str(), nullptr, nullptr);
    std::string json = result ? result : "";
    wc_free_string(result);
    std::cout << json << "\n";
    if(json.find("\"ok\": false") == std::string::npos) {
        std::cerr << "cancel did not fail conversion\n";
        return 1;
    }
    if(json.find("取消") == std::string::npos &&
       json.find("cancel") == std::string::npos) {
        std::cerr << "failure was not cancellation-specific\n";
        return 2;
    }
    std::cout << "cancel test passed\n";
    return 0;
}
