#pragma once

#ifdef __APPLE__
#include <pthread/qos.h>
#endif

namespace ou {
inline void set_worker_qos() {
#ifdef __APPLE__
    (void)pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
#endif
}
}
