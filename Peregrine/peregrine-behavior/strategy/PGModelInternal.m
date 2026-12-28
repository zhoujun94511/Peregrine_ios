#import "PGModelInternal.h"

void PGLRUDictSet(NSMutableDictionary *dict, NSMutableOrderedSet *order, id key, id value, NSUInteger limit)
{
    if(key == nil || value == nil) return;
    dict[key] = value;
    [order removeObject:key];
    [order addObject:key];
    while(order.count > limit)
    {
        id oldest = order.firstObject;
        [order removeObjectAtIndex:0];
        if(oldest != nil) [dict removeObjectForKey:oldest];
    }
}

void PGLRUSetAdd(NSMutableOrderedSet *orderedSet, id value, NSUInteger limit)
{
    if(value == nil) return;
    [orderedSet removeObject:value];
    [orderedSet addObject:value];
    while(orderedSet.count > limit)
    {
        [orderedSet removeObjectAtIndex:0];
    }
}

NSString *PGSemanticEdgeCompositeKey(NSString *loopKey, NSString *actionID)
{
    if(loopKey.length == 0 || actionID.length == 0) return @"";
    return [NSString stringWithFormat:@"%@|%@", loopKey, actionID];
}

NSString *PGModelStripDigits(NSString *text)
{
    if(text.length == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    BOOL prevSpace = NO;
    for(NSUInteger i = 0; i < text.length; i++)
    {
        unichar c = [text characterAtIndex:i];
        if(c >= '0' && c <= '9') continue;
        if([NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c])
        {
            if(!prevSpace && out.length > 0) [out appendString:@" "];
            prevSpace = YES;
            continue;
        }
        prevSpace = NO;
        [out appendFormat:@"%C", c];
    }
    return [[out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
}

NSString *PGCycleControlTag(NSString *act, PGElementNode *node)
{
    if(node == nil) return @"";
    NSString *ident = PGModelStripDigits(node.identifier ?: @"");
    NSString *label = PGModelStripDigits(node.label ?: @"");
    if(ident.length == 0 && label.length == 0) return @"";
    NSString *verb = PGModelStripDigits(act ?: @"CLICK");
    NSString *type = PGModelStripDigits(node.type ?: @"");
    return [NSString stringWithFormat:@"%@|%@|%@|%@", verb, type, ident, label];
}

NSString *PGRouteFailureKey(NSString *fromPageKey, NSString *actionID)
{
    if([actionID isEqual:@"BACK"] && fromPageKey.length > 0)
    {
        return [NSString stringWithFormat:@"%@@BACK", fromPageKey];
    }
    return actionID ?: @"";
}

NSString *PGPredictedEdgeKey(NSString *fromPageKey, NSString *actionID, NSString *expectedPageKey)
{
    if(fromPageKey.length == 0 || actionID.length == 0 || expectedPageKey.length == 0) return @"";
    return [NSString stringWithFormat:@"%@|%@|%@", fromPageKey, actionID, expectedPageKey];
}

NSString *PGExternalExitKey(NSString *pageKey, NSString *actionID)
{
    if(pageKey.length == 0 || actionID.length == 0) return @"";
    return [NSString stringWithFormat:@"%@|%@", pageKey, actionID];
}

PGElementNode *PGEnclosingCellForNode(PGElementNode *node, NSArray<PGElementNode *> *cells)
{
    if(node == nil) return nil;
    if([node.type.lowercaseString containsString:@"cell"]) return node;
    NSInteger left = node.rect.left, top = node.rect.top;
    NSInteger right = left + node.rect.width, bottom = top + node.rect.height;
    PGElementNode *best = nil;
    double smallestArea = DBL_MAX;
    for(PGElementNode *candidate in cells)
    {
        NSInteger cLeft = candidate.rect.left, cTop = candidate.rect.top;
        NSInteger cRight = cLeft + candidate.rect.width, cBottom = cTop + candidate.rect.height;
        if(left >= cLeft && top >= cTop && right <= cRight && bottom <= cBottom)
        {
            double area = (double)candidate.rect.width * (double)candidate.rect.height;
            if(area > 0 && area < smallestArea)
            {
                smallestArea = area;
                best = candidate;
            }
        }
    }
    return best;
}

NSString *PGFamilyShapeForCell(PGElementNode *node, PGElementNode *cell)
{
    if(node == nil || cell == nil) return nil;
    NSInteger wBucket = MAX((NSInteger)(cell.rect.width / 24), 1);
    NSInteger hBucket = MAX((NSInteger)(cell.rect.height / 24), 1);
    return [NSString stringWithFormat:@"cell|%@|%ldx%ld", node.type ?: @"", (long)wBucket, (long)hBucket];
}

NSString *PGListRowIdentityForCell(PGElementNode *node, PGElementNode *cell, NSArray<PGElementNode *> *flat)
{
    if(node == nil || cell == nil) return nil;
    NSString *raw = node.label.length > 0 ? node.label : (cell.label.length > 0 ? cell.label : nil);
    if(raw.length == 0)
    {
        for(PGElementNode *child in cell.children)
        {
            if(child.label.length > 0) { raw = child.label; break; }
        }
    }
    if(raw.length == 0)
    {
        // Flat public snapshots place row StaticTexts as top-level siblings inside cell.rect.
        NSInteger cLeft = cell.rect.left, cTop = cell.rect.top;
        NSInteger cRight = cLeft + cell.rect.width, cBottom = cTop + cell.rect.height;
        for(PGElementNode *item in flat)
        {
            if(item == cell || !item.visible || item.label.length == 0) continue;
            NSInteger iLeft = item.rect.left, iTop = item.rect.top;
            NSInteger iRight = iLeft + item.rect.width, iBottom = iTop + item.rect.height;
            if(iLeft >= cLeft && iTop >= cTop && iRight <= cRight && iBottom <= cBottom)
            {
                raw = item.label;
                break;
            }
        }
    }
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(trimmed.length == 0 || trimmed.length > 64) return nil;
    if([trimmed rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) return nil;
    return [NSString stringWithFormat:@"%@|%@", cell.type ?: @"Cell", trimmed.lowercaseString];
}
