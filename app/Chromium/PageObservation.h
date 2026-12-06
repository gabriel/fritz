#pragma once

#import <Foundation/Foundation.h>
#include "include/cef_browser.h"

// Read the main document through native CEF APIs. The completion receives only
// the bounded portable snapshot, or an error dictionary.
void FritzReadPage(CefRefPtr<CefBrowser> browser, NSURL *origin,
                   void (^completion)(NSDictionary *));
