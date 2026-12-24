#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct HondoSession HondoSession;
const char * _Nonnull hondo_catalog(void);
HondoSession * _Nonnull hondo_create(void);
void hondo_destroy(HondoSession * _Nonnull session);
void hondo_request(
    HondoSession * _Nonnull session,
    const uint8_t * _Nullable input, size_t len,
    void * _Nonnull context,
    void (* _Nonnull emit)(void * _Nonnull, const uint8_t * _Nonnull, size_t),
    bool (* _Nonnull cancelled)(void * _Nonnull)
);
