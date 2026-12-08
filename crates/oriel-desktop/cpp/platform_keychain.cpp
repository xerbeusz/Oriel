#include "oriel-desktop/include/platform.h"

#if defined(Q_OS_MACOS)
#include <Security/Security.h>
#include <QStringDecoder>
#include <CoreFoundation/CoreFoundation.h>
#include <cstddef>
#endif

namespace oriel::platform {

#if defined(Q_OS_MACOS)
// Keep the existing file-based keychain: the app is locally signed and
// existing items must remain accessible under the same service and account.
// Core Foundation objects are released on all paths; no secret is logged.
template <class T> class OwnedCF {
  public:
    explicit OwnedCF(T value = nullptr) : value_(value) {}
    ~OwnedCF() {
        if (value_)
            CFRelease(value_);
    }
    OwnedCF(const OwnedCF &) = delete;
    OwnedCF &operator=(const OwnedCF &) = delete;
    T get() const { return value_; }
    explicit operator bool() const { return value_ != nullptr; }

  private:
    T value_;
};

static CFMutableDictionaryRef new_dictionary() {
    return CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                     &kCFTypeDictionaryValueCallBacks);
}

static CFMutableDictionaryRef vault_query(rust::Str profile) {
    if (profile.size() != 36)
        return nullptr;
    OwnedCF<CFStringRef> account(CFStringCreateWithBytes(
        kCFAllocatorDefault, reinterpret_cast<const UInt8 *>(profile.data()),
        static_cast<CFIndex>(profile.size()), kCFStringEncodingUTF8, false));
    if (!account)
        return nullptr;
    auto query = new_dictionary();
    if (!query)
        return nullptr;
    CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
    CFDictionarySetValue(query, kSecAttrService, CFSTR("io.oriel.browser.rust.vault-master"));
    CFDictionarySetValue(query, kSecAttrAccount, account.get());
    return query;
}

// Narrow mutations to the single item that the legacy lookup would select,
// rather than updating/deleting all matching entries across the search list.
static OSStatus find_reference(CFMutableDictionaryRef query, CFTypeRef *result) {
    CFDictionarySetValue(query, kSecMatchLimit, kSecMatchLimitOne);
    CFDictionarySetValue(query, kSecReturnPersistentRef, kCFBooleanTrue);
    return SecItemCopyMatching(query, result);
}

static CFMutableDictionaryRef reference_query(CFTypeRef reference) {
    if (!reference || CFGetTypeID(reference) != CFDataGetTypeID())
        return nullptr;
    const void *values[] = {reference};
    OwnedCF<CFArrayRef> items(
        CFArrayCreate(kCFAllocatorDefault, values, 1, &kCFTypeArrayCallBacks));
    if (!items)
        return nullptr;
    auto query = new_dictionary();
    if (query) {
        CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
        CFDictionarySetValue(query, kSecMatchItemList, items.get());
    }
    return query;
}

bool remember_master_password(rust::Str profile, rust::Str password) {
    if (password.size() == 0 || password.size() > 4096)
        return false;
    OwnedCF<CFMutableDictionaryRef> query(vault_query(profile));
    if (!query)
        return false;
    // The Rust-owned bytes outlive these synchronous Security framework calls.
    OwnedCF<CFDataRef> data(CFDataCreateWithBytesNoCopy(
        kCFAllocatorDefault, reinterpret_cast<const UInt8 *>(password.data()),
        static_cast<CFIndex>(password.size()), kCFAllocatorNull));
    if (!data)
        return false;
    CFDictionarySetValue(query.get(), kSecValueData, data.get());
    OSStatus status = SecItemAdd(query.get(), nullptr);
    if (status != errSecDuplicateItem)
        return status == errSecSuccess;
    CFDictionaryRemoveValue(query.get(), kSecValueData);
    CFTypeRef raw = nullptr;
    status = find_reference(query.get(), &raw);
    OwnedCF<CFTypeRef> reference(raw);
    if (status != errSecSuccess)
        return false;
    OwnedCF<CFMutableDictionaryRef> target(reference_query(reference.get()));
    OwnedCF<CFMutableDictionaryRef> changes(new_dictionary());
    if (!target || !changes)
        return false;
    CFDictionarySetValue(changes.get(), kSecValueData, data.get());
    return SecItemUpdate(target.get(), changes.get()) == errSecSuccess;
}

rust::String read_master_password(rust::Str profile) {
    OwnedCF<CFMutableDictionaryRef> query(vault_query(profile));
    if (!query)
        return rust::String();
    CFDictionarySetValue(query.get(), kSecMatchLimit, kSecMatchLimitOne);
    CFDictionarySetValue(query.get(), kSecReturnData, kCFBooleanTrue);
    CFTypeRef raw = nullptr;
    const OSStatus status = SecItemCopyMatching(query.get(), &raw);
    OwnedCF<CFTypeRef> result(raw);
    if (status != errSecSuccess || !result || CFGetTypeID(result.get()) != CFDataGetTypeID())
        return rust::String();
    const auto data = static_cast<CFDataRef>(result.get());
    const auto length = CFDataGetLength(data);
    if (length <= 0 || length > 4096)
        return rust::String();
    const auto bytes = reinterpret_cast<const char *>(CFDataGetBytePtr(data));
    if (!bytes)
        return rust::String();
    QStringDecoder decoder(QStringDecoder::Utf8);
    QString decoded = decoder(QByteArrayView(bytes, length));
    const bool valid = !decoder.hasError();
    decoded.fill(QChar(0));
    // CFData returned by Security is immutable. Release it, not cast away
    // constness to wipe storage we don't own. Rust handles its secret lifetime.
    return valid ? rust::String(bytes, static_cast<std::size_t>(length)) : rust::String();
}

bool forget_master_password(rust::Str profile) {
    OwnedCF<CFMutableDictionaryRef> query(vault_query(profile));
    if (!query)
        return false;
    CFTypeRef raw = nullptr;
    const OSStatus status = find_reference(query.get(), &raw);
    OwnedCF<CFTypeRef> reference(raw);
    if (status == errSecItemNotFound)
        return true;
    if (status != errSecSuccess)
        return false;
    OwnedCF<CFMutableDictionaryRef> target(reference_query(reference.get()));
    if (!target)
        return false;
    const OSStatus removed = SecItemDelete(target.get());
    return removed == errSecSuccess || removed == errSecItemNotFound;
}
#else
bool remember_master_password(rust::Str, rust::Str) { return false; }
rust::String read_master_password(rust::Str) { return rust::String(); }
bool forget_master_password(rust::Str) { return false; }
#endif

} // namespace oriel::platform
