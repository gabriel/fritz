#import "Chromium.h"
#import "PageObservation.h"

#include "include/cef_app.h"
#include "include/cef_client.h"
#include "include/cef_cookie.h"
#include "include/cef_parser.h"
#include "include/cef_devtools_message_observer.h"
#include "include/wrapper/cef_library_loader.h"
#include "include/cef_application_mac.h"

#include <crt_externs.h>
#include <memory>
#include <set>
#include <utility>

namespace {

std::unique_ptr<CefScopedLibraryLoader> library;
bool initialized = false;
bool startupAttempted = false;
std::set<int> openBrowsers;
void (^shutdownCompletion)(void);
NSTimer *messageTimer;

// Some CEF distributions require the embedder to declare additional profile
// preferences. Read their defaults from the signed app's build-time resource.
class BrowserPreferences : public CefApp, public CefBrowserProcessHandler {
public:
    explicit BrowserPreferences(NSString *json) : json_(json) {}
    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
    void OnRegisterCustomPreferences(cef_preferences_type_t type,
                                     CefRawPtr<CefPreferenceRegistrar> registrar) override {
        if (type != CEF_PREFERENCES_TYPE_REQUEST_CONTEXT) return;
        auto parsed = CefParseJSON(CefString(json_.UTF8String), JSON_PARSER_RFC);
        if (!parsed || parsed->GetType() != VTYPE_DICTIONARY) { valid_ = false; return; }
        auto defaults = parsed->GetDictionary();
        CefDictionaryValue::KeyList keys;
        defaults->GetKeys(keys);
        for (const auto &key : keys) {
            if (!registrar->AddPreference(key, defaults->GetValue(key))) valid_ = false;
        }
    }
    bool valid() const { return valid_; }
private:
    bool valid_ = true;
    NSString *json_;
    IMPLEMENT_REFCOUNTING(BrowserPreferences);
};

void finishShutdown() {
    [messageTimer invalidate];
    messageTimer = nil;
    initialized = false;
    CefShutdown();
    library.reset();
}

NSString *string(const CefString &value) {
    return [NSString stringWithUTF8String:value.ToString().c_str()] ?: @"";
}

bool isWebURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    return ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) && url.host.length;
}

class SetCookieResult : public CefSetCookieCallback {
public:
    explicit SetCookieResult(void (^completion)(BOOL)) : completion_(completion) {}
    void OnComplete(bool success) override {
        auto completion = completion_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(success); });
    }
private:
    void (^completion_)(BOOL);
    IMPLEMENT_REFCOUNTING(SetCookieResult);
};

class FlushCookieResult : public CefCompletionCallback {
public:
    explicit FlushCookieResult(void (^completion)(BOOL)) : completion_(completion) {}
    void OnComplete() override {
        auto completion = completion_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(YES); });
    }
private:
    void (^completion_)(BOOL);
    IMPLEMENT_REFCOUNTING(FlushCookieResult);
};

// Registration owns the observer until the response or bounded timeout releases it.
class ScriptResult : public CefDevToolsMessageObserver {
public:
    explicit ScriptResult(void (^completion)(id _Nullable)) : completion_(completion) {}

    void start(CefRefPtr<CefBrowser> browser, NSString *script, bool isolated, int seconds) {
        registration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
        expression_ = script.UTF8String;
        if (isolated) {
            phase_ = Phase::FrameTree;
            send(browser, "Page.getFrameTree", nullptr);
        } else {
            evaluate(browser, 0);
        }
        CefRefPtr<ScriptResult> observer(this);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            observer->finish(nil);
        });
    }

    bool active() const { return completion_ != nil; }

    void finish(id _Nullable value) {
        registration_ = nullptr;
        auto completion = std::exchange(completion_, nil);
        if (completion) completion(value);
    }

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int resultID, bool success,
                               const void *result, size_t size) override {
        if (resultID != messageID_ || !active()) return;
        auto parsed = success ? CefParseJSON(CefString(static_cast<const char *>(result), size), JSON_PARSER_RFC) : nullptr;
        if (!parsed || parsed->GetType() != VTYPE_DICTIONARY) { finish(nil); return; }
        auto dictionary = parsed->GetDictionary();
        switch (phase_) {
        case Phase::FrameTree: {
            auto tree = dictionary->GetDictionary("frameTree");
            auto frame = tree ? tree->GetDictionary("frame") : nullptr;
            if (!frame || frame->GetString("id").empty()) { finish(nil); return; }
            auto parameters = CefDictionaryValue::Create();
            parameters->SetString("frameId", frame->GetString("id"));
            parameters->SetString("worldName", "Fritz Live Browser Tools");
            phase_ = Phase::IsolatedWorld;
            send(browser, "Page.createIsolatedWorld", parameters);
            break;
        }
        case Phase::IsolatedWorld: {
            int context = dictionary->GetInt("executionContextId");
            if (context <= 0) { finish(nil); return; }
            evaluate(browser, context);
            break;
        }
        case Phase::Evaluate: {
            auto value = dictionary->GetDictionary("result");
            id output = nil;
            if (value && value->GetType("value") == VTYPE_BOOL) {
                output = @(value->GetBool("value"));
            } else if (value && value->GetType("value") == VTYPE_STRING) {
                output = string(value->GetString("value"));
            }
            finish(output);
            break;
        }
        }
    }
private:
    enum class Phase { FrameTree, IsolatedWorld, Evaluate };
    Phase phase_ = Phase::Evaluate;
    CefRefPtr<CefRegistration> registration_;
    CefString expression_;
    int messageID_ = 0;
    void (^completion_)(id _Nullable);

    void send(CefRefPtr<CefBrowser> browser, const char *method, CefRefPtr<CefDictionaryValue> parameters) {
        messageID_ = browser->GetHost()->ExecuteDevToolsMethod(0, method, parameters);
        if (!messageID_) finish(nil);
    }

    void evaluate(CefRefPtr<CefBrowser> browser, int context) {
        auto parameters = CefDictionaryValue::Create();
        parameters->SetString("expression", expression_);
        parameters->SetBool("returnByValue", true);
        if (context) parameters->SetInt("contextId", context);
        phase_ = Phase::Evaluate;
        send(browser, "Runtime.evaluate", parameters);
    }

    IMPLEMENT_REFCOUNTING(ScriptResult);
};

class PageClient : public CefClient, public CefLifeSpanHandler, public CefDisplayHandler,
                   public CefLoadHandler, public CefRequestHandler, public CefDownloadHandler,
                   public CefPermissionHandler, public CefJSDialogHandler {
public:
    explicit PageClient(FritzChromiumPage *owner, NSURL *url) : owner_(owner), url_(url) {}

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        openBrowsers.insert(browser->GetIdentifier());
    }

    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        // A tab owns a child view. CEF's default action closes the whole window.
        NSView *child = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([child.window.firstResponder isKindOfClass:NSView.class] &&
                [(NSView *)child.window.firstResponder isDescendantOf:child]) {
                [child.window makeFirstResponder:nil];
            }
            [child removeFromSuperview];
        });
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        openBrowsers.erase(browser->GetIdentifier());
        if (openBrowsers.empty() && shutdownCompletion) {
            // Return to the AppKit loop before shutting down CEF.
            dispatch_async(dispatch_get_main_queue(), ^{
                auto completion = std::exchange(shutdownCompletion, nil);
                finishShutdown();
                completion();
            });
        }
    }

    bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, int,
                       const CefString &url, const CefString &, WindowOpenDisposition,
                       bool userGesture, const CefPopupFeatures &, CefWindowInfo &,
                       CefRefPtr<CefClient> &, CefBrowserSettings &,
                       CefRefPtr<CefDictionaryValue> &, bool *) override {
        if (userGesture && isWebURL([NSURL URLWithString:string(url)])) {
            browser->GetMainFrame()->LoadURL(url);
        }
        return true;
    }

    bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request, bool, bool) override {
        return frame->IsMain() && !isWebURL([NSURL URLWithString:string(request->GetURL())]);
    }

    bool CanDownload(CefRefPtr<CefBrowser>, const CefString &, const CefString &) override {
        return false;
    }

    bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem>,
                          const CefString &, CefRefPtr<CefBeforeDownloadCallback>) override {
        return true;
    }

    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                        const CefString &, uint32_t,
                                        CefRefPtr<CefMediaAccessCallback> callback) override {
        callback->Cancel();
        return true;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t, const CefString &, uint32_t,
                                CefRefPtr<CefPermissionPromptCallback> callback) override {
        callback->Continue(CEF_PERMISSION_RESULT_DENY);
        return true;
    }

    bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString &, JSDialogType,
                    const CefString &, const CefString &, CefRefPtr<CefJSDialogCallback>,
                    bool &suppress) override {
        suppress = true;
        return false;
    }

    bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser>, const CefString &, bool,
                              CefRefPtr<CefJSDialogCallback> callback) override {
        callback->Continue(true, "");
        return true;
    }

    void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                         const CefString &url) override {
        NSURL *address = [NSURL URLWithString:string(url)];
        if (frame->IsMain() && isWebURL(address)) {
            url_ = address;
            publish(browser);
        }
    }

    void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString &title) override {
        title_ = string(title);
        publish(browser);
    }

    void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool, bool, bool) override {
        publish(browser);
    }

    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                     TransitionType) override {
        if (!frame->IsMain()) return;
        error_ = nil;
        publish(browser);
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode code,
                     const CefString &error, const CefString &) override {
        if (frame->IsMain() && code != ERR_ABORTED) {
            error_ = [@"Could not load the page: " stringByAppendingString:string(error)];
            publish(browser);
        }
    }

    void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus, int,
                                   const CefString &) override {
        error_ = @"The page process closed. Reload to try again.";
        publish(browser);
    }

    void navigate(CefRefPtr<CefBrowser> browser, NSURL *url) {
        url_ = url;
        error_ = nil;
        publish(browser);
        browser->GetMainFrame()->LoadURL(url.absoluteString.UTF8String);
    }

    void publish(CefRefPtr<CefBrowser> browser) {
        auto change = owner_.onChange;
        if (change) {
            change(url_, title_ ?: @"", browser->IsLoading(), browser->CanGoBack(),
                   browser->CanGoForward(), error_);
        }
    }

private:
    __weak FritzChromiumPage *owner_;
    NSURL *url_;
    NSString *title_;
    NSString *error_;
    IMPLEMENT_REFCOUNTING(PageClient);
};

}  // namespace

@interface FritzChromiumApplication () <CefAppProtocol>
@property(nonatomic, assign, getter=isHandlingSendEvent) BOOL handlingSendEvent;
@end

@implementation FritzChromiumApplication
+ (void)prepare {
    [self sharedApplication];
}

- (void)sendEvent:(NSEvent *)event {
    if (initialized) {
        CefScopedSendingEvent sending;
        [super sendEvent:event];
    } else {
        [super sendEvent:event];
    }
}

+ (BOOL)startBrowserWithDataDirectory:(NSURL *)directory workspace:(NSUUID *)workspace {
    if (startupAttempted) return initialized;
    startupAttempted = true;

    NSString *storage = [NSBundle.mainBundle objectForInfoDictionaryKey:@"FritzBrowserStorageIdentifier"];
    NSString *service = [NSBundle.mainBundle objectForInfoDictionaryKey:@"FritzBrowserKeychainService"];
    NSString *account = [NSBundle.mainBundle objectForInfoDictionaryKey:@"FritzBrowserKeychainAccount"];
    if (![NSApp isKindOfClass:self] || !storage.length || !service.length || !account.length) return NO;
    if (workspace) service = [service stringByAppendingFormat:@".%@", workspace.UUIDString];
    directory = [directory URLByAppendingPathComponent:storage isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                               withIntermediateDirectories:YES attributes:nil error:nullptr]) return NO;

    library = std::make_unique<CefScopedLibraryLoader>();
    if (!library->LoadInMain()) return NO;

    CefSettings settings;
    settings.command_line_args_disabled = true;
    settings.log_severity = LOGSEVERITY_ERROR;
    CefString(&settings.log_file) = [directory URLByAppendingPathComponent:@"chromium.log"].path.UTF8String;
    CefString(&settings.root_cache_path) = directory.path.UTF8String;
    CefString(&settings.cache_path) = directory.path.UTF8String;
    CefString(&settings.keychain_service_name) = service.UTF8String;
    CefString(&settings.keychain_account_name) = account.UTF8String;
    CefMainArgs args(*_NSGetArgc(), *_NSGetArgv());
    CefRefPtr<BrowserPreferences> app;
    NSURL *defaultsURL = [NSBundle.mainBundle URLForResource:@"CEFPreferenceDefaults" withExtension:@"json"];
    if (defaultsURL) {
        NSString *json = [NSString stringWithContentsOfURL:defaultsURL encoding:NSUTF8StringEncoding error:nil];
        if (!json) return NO;
        app = new BrowserPreferences(json);
    }
    initialized = CefInitialize(args, settings, app, nullptr);
    if (initialized && app && !app->valid()) {
        finishShutdown();
        return NO;
    }
    if (initialized) {
        messageTimer = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *) {
            CefDoMessageLoopWork();
        }];
        [NSRunLoop.mainRunLoop addTimer:messageTimer forMode:NSDefaultRunLoopMode];
    }
    return initialized;
}

+ (BOOL)finishBrowserShutdown:(void (^)(void))completion {
    if (!initialized) return YES;
    if (openBrowsers.empty()) {
        finishShutdown();
        return YES;
    }
    shutdownCompletion = completion;
    return NO;
}
@end

@implementation FritzChromiumPage {
    CefRefPtr<PageClient> _client;
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<ScriptResult> _fill;
    CefRefPtr<ScriptResult> _toolScript;
    NSString *_toolToken;
}

+ (void)setCookieWithURL:(NSURL *)url name:(NSString *)name value:(NSString *)value
                  domain:(NSString *)domain path:(NSString *)path secure:(BOOL)secure
                httpOnly:(BOOL)httpOnly expires:(NSDate *)expires sameSite:(NSInteger)sameSite
              completion:(void (^)(BOOL))completion {
    if (!initialized) { completion(NO); return; }
    CefCookie cookie;
    CefString(&cookie.name) = name.UTF8String;
    CefString(&cookie.value) = value.UTF8String;
    CefString(&cookie.domain) = domain.UTF8String;
    CefString(&cookie.path) = path.UTF8String;
    cookie.secure = secure;
    cookie.httponly = httpOnly;
    cookie.has_expires = expires != nil;
    if (expires) cookie.expires.val = (int64_t)((expires.timeIntervalSince1970 + 11644473600.0) * 1000000.0);
    cookie.same_site = sameSite == 0 ? CEF_COOKIE_SAME_SITE_NO_RESTRICTION :
                       sameSite == 1 ? CEF_COOKIE_SAME_SITE_LAX_MODE :
                       sameSite == 2 ? CEF_COOKIE_SAME_SITE_STRICT_MODE : CEF_COOKIE_SAME_SITE_UNSPECIFIED;
    auto manager = CefCookieManager::GetGlobalManager(nullptr);
    if (!manager || !manager->SetCookie(url.absoluteString.UTF8String, cookie, new SetCookieResult(completion))) completion(NO);
}

+ (void)flushCookies:(void (^)(BOOL))completion {
    if (!initialized) { completion(NO); return; }
    auto manager = CefCookieManager::GetGlobalManager(nullptr);
    if (!manager || !manager->FlushStore(new FlushCookieResult(completion))) completion(NO);
}

- (void)readPageAtOrigin:(NSURL *)origin completion:(void (^)(NSData *_Nullable))completion {
    FritzReadPage(_browser, origin, ^(NSDictionary *result) {
        completion([NSJSONSerialization dataWithJSONObject:result options:0 error:nil]);
    });
}

- (void)evaluateFillScript:(NSString *)script completion:(void (^)(BOOL))completion {
    if (!_browser) { completion(NO); return; }
    if (_fill) _fill->finish(nil);
    _fill = new ScriptResult(^(id value) {
        completion([value isKindOfClass:NSNumber.class] && [value boolValue]);
    });
    _fill->start(_browser, script, false, 10);
}

- (void)evaluateToolScript:(NSString *)script token:(NSString *)token completion:(void (^)(NSString *_Nullable))completion {
    if (!_browser || (_toolScript && _toolScript->active())) { completion(nil); return; }
    _toolToken = [token copy];
    _toolScript = new ScriptResult(^(id value) {
        completion([value isKindOfClass:NSString.class] ? value : nil);
    });
    _toolScript->start(_browser, script, true, 3);
}

- (void)cancelToolScript:(NSString *)token {
    if (_toolScript && [_toolToken isEqualToString:token]) _toolScript->finish(nil);
}

- (instancetype)init {
    self = [super init];
    if (self) _view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    return self;
}

- (void)load:(NSURL *)url {
    if (!_browser) {
        if (!initialized) {
            if (self.onChange) self.onChange(url, @"", NO, NO, NO, @"Chromium could not start.");
            return;
        }
        _client = new PageClient(self, url);
        CefWindowInfo window;
        window.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
        window.SetAsChild((__bridge CefWindowHandle)self.view, CefRect(0, 0, NSWidth(self.view.bounds),
                                                                       NSHeight(self.view.bounds)));
        CefBrowserSettings settings;
        _browser = CefBrowserHost::CreateBrowserSync(window, _client, url.absoluteString.UTF8String,
                                                     settings, nullptr, nullptr);
        if (!_browser) {
            if (self.onChange) self.onChange(url, @"", NO, NO, NO, @"Chromium could not open a page.");
        } else {
            _client->publish(_browser);
        }
        return;
    }
    _client->navigate(_browser, url);
}

- (void)goBack { if (_browser) _browser->GoBack(); }
- (void)goForward { if (_browser) _browser->GoForward(); }
- (void)reload { if (_browser) _browser->Reload(); }
- (void)stop { if (_browser) _browser->StopLoad(); }
- (void)close {
    if (_fill) { _fill->finish(nil); _fill = nullptr; }
    if (_toolScript) { _toolScript->finish(nil); _toolScript = nullptr; }
    _toolToken = nil;
    self.onChange = nil;
    if (_browser) {
        _browser->GetHost()->CloseBrowser(true);
        _browser = nullptr;
        _client = nullptr;
    }
}
@end
