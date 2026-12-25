#import "YouTube.h"

BOOL TLVideoID(NSString *value) {
    return [value length] == 11 && [value rangeOfCharacterFromSet:
            [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"] invertedSet]].location == NSNotFound;
}

static BOOL shortDuration(TLJSON *json, int node) {
    int overlay = [json find:@"thumbnailOverlayTimeStatusRenderer" in:[json field:@"thumbnailOverlays" in:node]];
    NSString *style = [json string:[json field:@"style" in:overlay]];
    if ([style isEqualToString:@"SHORTS"]) return YES;
    NSString *seconds = [json string:[json field:@"lengthSeconds" in:node]];
    NSString *duration = [json text:[json field:@"lengthText" in:node]];
    if (![duration length]) duration = [json text:[json field:@"text" in:overlay]];
    NSArray *parts = [seconds length] ? [NSArray arrayWithObject:seconds] : [duration componentsSeparatedByString:@":"];
    if (![parts count] || [parts count] > 2) return NO;
    int total = 0;
    for (NSString *part in parts) {
        if (![part length] || [part length] > 3 ||
            [part rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound) return NO;
        total = total * 60 + [part intValue];
    }
    return total > 0 && total <= 60;
}

static void videos(TLJSON *j, int node, NSMutableArray *items, NSMutableSet *seen, BOOL shortsOnly) {
    if (!node || [items count] >= 40) return;
    int shortNode = [j field:@"shortsLockupViewModel" in:node];
    if (!shortNode) shortNode = [j field:@"reelItemRenderer" in:node];
    if (shortNode) node = shortNode;
    int title = [j field:@"title" in:node];
    if (!title) title = [j field:@"headline" in:node];
    if (!title) title = [j find:@"title" in:[j field:@"metadata" in:node]];
    if (!title) title = [j field:@"primaryText" in:[j field:@"overlayMetadata" in:node]];
    if (!title && shortNode) title = [j field:@"accessibilityText" in:node];
    if (title) {
        NSString *videoID = [j string:[j field:@"videoId" in:node]];
        if (!videoID) videoID = [j string:[j find:@"videoId" in:[j field:@"onTap" in:node]]];
        if (TLVideoID(videoID)) {
            if ([seen containsObject:videoID] || (shortsOnly && !shortNode && !shortDuration(j, node))) return;
            NSString *name = [j text:title];
            if (![name length]) return;
            int byline = [j field:@"shortBylineText" in:node];
            if (!byline) byline = [j field:@"ownerText" in:node];
            if (!byline) byline = [j field:@"longBylineText" in:node];
            NSString *channel = [j string:[j find:@"browseId" in:byline]] ?: @"";
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:videoID, @"id", name, @"title",
                [j text:byline], @"author", channel, @"channel", nil]];
            [seen addObject:videoID];
            return;
        }
    }
    for (int child = [j first:node]; child && [items count] < 40; child = [j next:child])
        videos(j, child, items, seen, shortsOnly);
}

NSArray *TLVideos(TLJSON *json, int root, BOOL shortsOnly) {
    NSMutableArray *items = [NSMutableArray array];
    videos(json, root, items, [NSMutableSet set], shortsOnly);
    return items;
}
