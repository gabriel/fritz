#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct FitzRoySession FitzRoySession;
const char * _Nonnull fitz_roy_catalog(void);
FitzRoySession * _Nonnull fitz_roy_create(void);
void fitz_roy_destroy(FitzRoySession * _Nonnull session);
void fitz_roy_request(
    FitzRoySession * _Nonnull session,
    const uint8_t * _Nullable input, size_t len,
    void * _Nonnull context,
    void (* _Nonnull emit)(void * _Nonnull, const uint8_t * _Nonnull, size_t),
    bool (* _Nonnull cancelled)(void * _Nonnull)
);
