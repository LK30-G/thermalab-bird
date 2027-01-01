// c++ -std=c++17 -pthread test/native/uvc_drain_test.cpp packages/flutter_ffi_uvc/src/common/uvc_requests.cpp -o /tmp/uvc-drain && /tmp/uvc-drain
#include "../../packages/flutter_ffi_uvc/src/common/uvc_requests_internal.h"
#include <cassert>
#include <chrono>
#include <future>
#include <memory>

using namespace std::chrono_literals;

// Exercise the production request worker, replacing just the USB backend.
struct uvc_session {
  uint64_t id;
  int blocked;
  std::promise<void> release, finalized;
  std::shared_future<void> gate = release.get_future().share();
  std::promise<int> reply;
};

uint64_t uvc_session_id(uvc_session *s) { return s->id; }
int uvc_session_acquire(uvc_session *) { return 1; }
void uvc_session_release(uvc_session *) {}
void uvc_session_finalize(uvc_session *s) { s->finalized.set_value(); }
void uvc_stop_preview(uvc_session *s) {
  if (s->blocked == UVC_REQUEST_STOP) s->gate.wait();
}
void uvc_close_device(uvc_session *s) {
  if (s->blocked == UVC_REQUEST_CLOSE) s->gate.wait();
}
void uvc_set_error_listener(uvc_session *, uvc_error_listener_t, void *) {}
int uvc_start_preview(uvc_session *, int, int, int, int) { return 0; }
int uvc_open_fd(uvc_session *, int) { return 0; }
int uvc_get_supported_modes(uvc_session *, uvc_mode_t *, int) { return 0; }
int uvc_ctrl_set(uvc_session *, int, int32_t) { return 0; }
int64_t uvc_error_count(uvc_session *) { return 0; }
int64_t uvc_latest_frame_sequence(uvc_session *) { return 0; }
const char *uvc_last_error(uvc_session *) { return ""; }

void done(void *context, int64_t, int op, int result) {
  if (op != UVC_REQUEST_DESTROY)
    static_cast<uvc_session *>(context)->reply.set_value(result);
}

int main() {
  uint64_t id = 1;
  for (int stage : {UVC_REQUEST_STOP, UVC_REQUEST_CLOSE}) {
    uvc_session old{id++, stage}, fresh{id++, 0};
    assert(uvc_set_request_listener(&old, done, &old) == 0);
    auto reply = old.reply.get_future();
    auto freed = old.finalized.get_future();
    if (stage == UVC_REQUEST_STOP) uvc_request_stop(&old);
    else uvc_request_close(&old);
    assert(reply.wait_for(3s) == std::future_status::ready);
    assert(reply.get() == -7);
    uvc_request_destroy(&old);

    assert(uvc_set_request_listener(&fresh, done, &fresh) == 0);
    auto opened = fresh.reply.get_future();
    auto request = uvc_request_open(&fresh);
    uvc_supply_fd(&fresh, request, 42);
    assert(opened.wait_for(1s) == std::future_status::ready);
    assert(opened.get() == 0);
    assert(freed.wait_for(20ms) == std::future_status::timeout);
    old.release.set_value();
    assert(freed.wait_for(1s) == std::future_status::ready);
    auto closed = fresh.finalized.get_future();
    uvc_request_destroy(&fresh);
    assert(closed.wait_for(1s) == std::future_status::ready);
  }
}
