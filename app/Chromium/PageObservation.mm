#import "PageObservation.h"
#include "include/cef_devtools_message_observer.h"
#include <algorithm>
#include <utility>

namespace {
NSDictionary *failure(NSString *message) { return @{@"error": message}; }

bool sameOrigin(NSURL *left, NSURL *right) {
    auto port = [](NSURL *url) { return url.port ?: ([url.scheme.lowercaseString isEqual:@"https"] ? @443 : @80); };
    return left.host.length && [left.host.lowercaseString isEqual:right.host.lowercaseString] &&
        [left.scheme.lowercaseString isEqual:right.scheme.lowercaseString] && [port(left) isEqual:port(right)];
}

NSDictionary *fact(id value) { return @{@"value": value, @"source": @"accessibility"}; }

// Never copy AX values, descriptions, URLs from individual nodes, or editable
// descendants. Only scoped labels and typed control state enter the transport.
class Snapshot {
public:
    NSDictionary *build(NSArray *nodes, NSString *url) {
        NSDictionary *root = nodes.firstObject;
        if (![root[@"role"][@"value"] isEqual:@"RootWebArea"])
            return failure(@"The main document has no accessibility tree.");
        for (NSDictionary *node in nodes) index_[node[@"nodeId"]] = node;
        visit(root, @"", 0);
        NSDictionary *result = @{@"version": @"1", @"url": url, @"title": bounded(root[@"name"][@"value"]),
                                 @"controls": controls_, @"content": blocks_, @"truncated": @(partial_)};
        return result;
    }
private:
    NSMutableDictionary *index_ = [NSMutableDictionary dictionary];
    NSMutableArray *blocks_ = [NSMutableArray array];
    NSMutableArray *controls_ = [NSMutableArray array];
    NSUInteger bytes_ = 0;
    bool partial_ = false;

    NSString *bounded(NSString *text) {
        if (![text isKindOfClass:NSString.class]) return @"";
        if (text.length <= 512) return text;
        partial_ = true;
        NSUInteger end = CFStringIsSurrogateHighCharacter([text characterAtIndex:511]) ? 511 : 512;
        return [text substringToIndex:end];
    }

    void append(NSMutableArray *rows, NSDictionary *row) {
        NSUInteger size = [NSJSONSerialization dataWithJSONObject:row options:0 error:nil].length;
        if (bytes_ + size > 40000) { partial_ = true; return; }
        bytes_ += size;
        [rows addObject:row];
    }

    void visit(NSDictionary *node, NSString *context, unsigned depth) {
        if (!node) { partial_ = true; return; }
        if (depth > 128 || blocks_.count + controls_.count >= 250 || bytes_ >= 40000) {
            partial_ = true; return;
        }
        NSString *role = node[@"role"][@"value"];
        if ((depth && [role isEqual:@"RootWebArea"]) || [role isEqual:@"Iframe"] || [role isEqual:@"IframePresentational"]) { partial_ = true; return; }
        NSMutableDictionary *states = [NSMutableDictionary dictionary];
        NSNumber *level = nil;
        bool editable = [role isEqual:@"textbox"] || [role isEqual:@"searchbox"];
        for (NSDictionary *property in node[@"properties"]) {
            NSString *key = property[@"name"];
            id value = property[@"value"][@"value"];
            if ([key isEqual:@"editable"] && value && ![value isEqual:@NO]) editable = true;
            if ([key isEqual:@"level"] && [value isKindOfClass:NSNumber.class]) level = value;
            if (![@[@"selected", @"checked", @"disabled", @"expanded", @"pressed", @"required", @"readonly"] containsObject:key]) continue;
            if ([value isKindOfClass:NSNumber.class]) states[key] = fact(@([value boolValue]));
            else if ([value isEqual:@"true"] || [value isEqual:@"false"]) states[key] = fact(@([value isEqual:@"true"]));
            else if ([value isEqual:@"mixed"]) states[[key stringByAppendingString:@"Mixed"]] = fact(@YES);
        }
        if (![node[@"ignored"] boolValue]) {
            NSString *name = bounded(node[@"name"][@"value"]);
            if (editable) {
                for (NSDictionary *source in node[@"name"][@"sources"]) {
                    if ([source[@"superseded"] boolValue] || !source[@"value"]) continue;
                    if ([source[@"type"] isEqual:@"contents"] || [source[@"type"] isEqual:@"value"]) name = @"";
                }
            }
            if ([role isEqual:@"heading"] || [role isEqual:@"StaticText"]) {
                if (!editable && name.length) {
                    NSMutableDictionary *block = [@{@"kind": [role isEqual:@"heading"] ? @"heading" : @"paragraph",
                        @"text": name, @"context": context} mutableCopy];
                    if (level) block[@"level"] = @(std::clamp(level.integerValue, 1L, 6L));
                    append(blocks_, block);
                }
            } else if ([role isEqual:@"region"] || [role isEqual:@"article"] || [role isEqual:@"form"] ||
                       [role isEqual:@"group"] || [role isEqual:@"listbox"] || [role isEqual:@"main"]) {
                context = bounded(name.length ? [NSString stringWithFormat:@"%@ %@", role, name] : role);
            } else if (editable || [@[@"button", @"checkbox", @"radio", @"switch", @"combobox", @"option",
                @"link", @"slider", @"spinbutton", @"tab", @"menuitem", @"menuitemcheckbox", @"menuitemradio",
                @"treeitem", @"togglebutton", @"DisclosureTriangle"] containsObject:role] || states.count) {
                append(controls_, @{@"role": fact(role), @"name": fact(name), @"states": states, @"context": context});
            }
        }
        if (editable || [role isEqual:@"StaticText"]) return;
        for (NSString *child in node[@"childIds"]) visit(index_[child], context, depth + 1);
    }
};

class Reader : public CefDevToolsMessageObserver {
public:
    Reader(NSURL *origin, void (^completion)(NSDictionary *)) : origin_(origin), completion_(completion) {}
    void start(CefRefPtr<CefBrowser> browser) {
        registration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
        send(browser, "Page.getFrameTree", nullptr);
        CefRefPtr<Reader> self(this);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            self->finish(failure(@"The page inspection timed out."));
        });
    }
    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int id, bool success, const void *data, size_t size) override {
        if (!completion_ || id != request_) return;
        if (!success || size > 4 * 1024 * 1024) { finish(failure(@"The page inspection failed or exceeded the capture limit.")); return; }
        NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:data length:size] options:0 error:nil];
        if (![reply isKindOfClass:NSDictionary.class]) { finish(failure(@"Invalid Chromium inspection response.")); return; }
        if (phase_ == Phase::Tree) {
            snapshot_ = Snapshot().build(reply[@"nodes"], url_);
            phase_ = Phase::Verify;
            send(browser, "Page.getFrameTree", nullptr);
            return;
        }
        NSDictionary *frame = reply[@"frameTree"][@"frame"];
        NSString *url = frame[@"url"];
        if (![url isKindOfClass:NSString.class] || !sameOrigin([NSURL URLWithString:url], origin_) ||
            ![frame[@"loaderId"] length] || ![frame[@"id"] length]) {
            finish(failure(@"The tab left the referenced website or has no active document.")); return;
        }
        if (phase_ == Phase::Verify) {
            bool unchanged = [loader_ isEqual:frame[@"loaderId"]] && [frame_ isEqual:frame[@"id"]] && [url_ isEqual:url];
            finish(unchanged ? snapshot_ : failure(@"The document changed during inspection. Inspect again."));
            return;
        }
        url_ = url; loader_ = frame[@"loaderId"]; frame_ = frame[@"id"];
        auto params = CefDictionaryValue::Create();
        params->SetString("frameId", frame_.UTF8String);
        phase_ = Phase::Tree;
        send(browser, "Accessibility.getFullAXTree", params);
    }
private:
    enum class Phase { Document, Tree, Verify };
    Phase phase_ = Phase::Document;
    NSURL *origin_;
    NSString *url_, *loader_, *frame_;
    NSDictionary *snapshot_;
    void (^completion_)(NSDictionary *);
    CefRefPtr<CefRegistration> registration_;
    int request_ = 0;
    void send(CefRefPtr<CefBrowser> browser, const char *method, CefRefPtr<CefDictionaryValue> params) {
        CefRefPtr<Reader> self(this);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->completion_) return;
            self->request_ = browser->GetHost()->ExecuteDevToolsMethod(0, method, params);
            if (!self->request_) self->finish(failure(@"Chromium could not start page inspection."));
        });
    }
    void finish(NSDictionary *result) {
        auto completion = std::exchange(completion_, nil);
        if (!completion) return;
        CefRefPtr<Reader> self(this);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->registration_ = nullptr;
            completion(result);
        });
    }
    IMPLEMENT_REFCOUNTING(Reader);
};
}

void FritzReadPage(CefRefPtr<CefBrowser> browser, NSURL *origin, void (^completion)(NSDictionary *)) {
    if (!browser || browser->IsLoading()) { completion(failure(@"The browser tab is unavailable or loading.")); return; }
    CefRefPtr<Reader> reader(new Reader(origin, completion));
    reader->start(browser);
}
