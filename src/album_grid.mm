// foo_album_grid - an album-art tile view of the foobar2000 Media Library (macOS)
//
// Layout element names: "album-grid" (or "Album Grid")
// Optional layout parameters:
//   size=160              minimum tile width in points (80-400)
//   playlist="Album Grid" playlist that double-click / Play replaces and plays
//   sort="..."            title formatting used to order albums and their tracks
//   group="..."           title formatting that decides which tracks form one album

#import "stdafx.h"
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>

#include <memory>
#include <vector>

namespace {
// Default title formatting. %album artist% falls back to %artist% automatically.
const char* const kDefaultSort =
    "%album artist%|%date%|%album%|%discnumber%|%tracknumber%|%path_sort%";
const char* const kDefaultGroup =
    "$lower(%album artist%)|$lower($if2(%album%,$directory(%path%)))";
const char* const kTitleFormat = "$if2(%album%,$directory(%path%))";
const char* const kArtistFormat = "%album artist%";
const char* const kYearFormat = "$year(%date%)";

constexpr CGFloat kSpacing = 18;
constexpr CGFloat kInset = 18;
constexpr CGFloat kLabelBlock = 42;  // room under each cover for two lines of text

NSString* const kItemIdentifier = @"FooAlbumGridItem";

NSString* toNS(const char* s) {
    NSString* r = s ? [NSString stringWithUTF8String:s] : nil;
    return r ?: @"";
}

// Decodes and downsizes an image in one step (ImageIO does this without decoding the full image).
NSImage* makeThumbnail(const void* data, size_t size, CGFloat maxPixels, NSUInteger* outCost) {
    CFDataRef cf = CFDataCreate(NULL, (const UInt8*)data, (CFIndex)size);
    if (!cf) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData(cf, NULL);
    CFRelease(cf);
    if (!src) return nil;
    NSDictionary* opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (id)kCGImageSourceShouldCacheImmediately : @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize : @(maxPixels),
    };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (!cg) return nil;
    size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg);
    NSImage* img = [[NSImage alloc] initWithCGImage:cg size:NSMakeSize(w, h)];
    CGImageRelease(cg);
    if (outCost) *outCost = w * h * 4;
    return img;
}
}  // namespace

// ============================================================================
#pragma mark - Model

@interface FooAlbumGridAlbum : NSObject
@property(nonatomic, copy) NSString* key;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* artist;
@property(nonatomic, copy) NSString* year;
@property(nonatomic, copy) NSString* searchText;
@end

@implementation FooAlbumGridAlbum {
@public
    metadb_handle_list _tracks;
}
@end

// ============================================================================
#pragma mark - Tile views

// Draws the cover with aspect-fill, a placeholder when there is none, and the selection ring.
@interface FooAlbumGridCoverView : NSView
@property(nonatomic, strong) NSImage* image;
@property(nonatomic) BOOL selected;
@end

@implementation FooAlbumGridCoverView {
    NSImageView* _placeholder;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
        self.layer.cornerRadius = 6;
        self.layer.masksToBounds = YES;
        self.layer.contentsGravity = kCAGravityResizeAspectFill;

        NSImage* note = [NSImage imageWithSystemSymbolName:@"music.note" accessibilityDescription:nil];
        _placeholder = [NSImageView imageViewWithImage:note ?: [NSImage new]];
        _placeholder.translatesAutoresizingMaskIntoConstraints = NO;
        _placeholder.contentTintColor = [NSColor tertiaryLabelColor];
        _placeholder.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:32
                                                                                          weight:NSFontWeightRegular];
        [self addSubview:_placeholder];
        [NSLayoutConstraint activateConstraints:@[
            [_placeholder.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_placeholder.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (NSView*)hitTest:(NSPoint)point { return nil; }  // let the collection view handle clicks
- (void)setImage:(NSImage*)image {
    _image = image;
    _placeholder.hidden = (image != nil);
    self.needsDisplay = YES;
}
- (void)setSelected:(BOOL)selected {
    _selected = selected;
    self.needsDisplay = YES;
}
- (void)updateLayer {
    CALayer* layer = self.layer;
    layer.contents = _image;  // CALayer takes an NSImage directly on macOS
    layer.backgroundColor = [NSColor quaternaryLabelColor].CGColor;
    layer.borderWidth = _selected ? 3 : 0;
    layer.borderColor = [NSColor controlAccentColor].CGColor;
}
@end

@interface FooAlbumGridTileView : NSView
@end
@implementation FooAlbumGridTileView
// Take clicks for the whole tile (cover and labels) so the collection view sees which item was hit.
- (NSView*)hitTest:(NSPoint)point {
    return [super hitTest:point] ? self : nil;
}
// Right-clicks go to the collection view's menu.
- (NSMenu*)menuForEvent:(NSEvent*)event {
    for (NSView* v = self.superview; v; v = v.superview) {
        if ([v isKindOfClass:[NSCollectionView class]]) return [v menuForEvent:event];
    }
    return nil;
}
@end

@interface FooAlbumGridItem : NSCollectionViewItem
@property(nonatomic, strong) FooAlbumGridAlbum* album;
@property(nonatomic, strong) FooAlbumGridCoverView* cover;
@property(nonatomic, strong) NSTextField* titleLabel;
@property(nonatomic, strong) NSTextField* artistLabel;
@end

@implementation FooAlbumGridItem
- (void)loadView {
    NSView* root = [[FooAlbumGridTileView alloc] initWithFrame:NSMakeRect(0, 0, 160, 160 + kLabelBlock)];

    _cover = [[FooAlbumGridCoverView alloc] initWithFrame:NSZeroRect];
    _cover.translatesAutoresizingMaskIntoConstraints = NO;

    _titleLabel = [NSTextField labelWithString:@""];
    _titleLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    _titleLabel.textColor = [NSColor labelColor];

    _artistLabel = [NSTextField labelWithString:@""];
    _artistLabel.font = [NSFont systemFontOfSize:11];
    _artistLabel.textColor = [NSColor secondaryLabelColor];

    for (NSTextField* f in @[ _titleLabel, _artistLabel ]) {
        f.translatesAutoresizingMaskIntoConstraints = NO;
        f.lineBreakMode = NSLineBreakByTruncatingTail;
        f.maximumNumberOfLines = 1;
        f.usesSingleLineMode = YES;
        [f setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    }

    [root addSubview:_cover];
    [root addSubview:_titleLabel];
    [root addSubview:_artistLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_cover.topAnchor constraintEqualToAnchor:root.topAnchor],
        [_cover.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [_cover.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_cover.heightAnchor constraintEqualToAnchor:_cover.widthAnchor],
        [_titleLabel.topAnchor constraintEqualToAnchor:_cover.bottomAnchor constant:6],
        [_titleLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [_titleLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_artistLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:1],
        [_artistLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [_artistLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
    ]];
    self.view = root;
}
- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    _cover.selected = selected;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    _album = nil;
    _cover.image = nil;
    _cover.selected = NO;
}
@end

// ============================================================================
#pragma mark - Collection view (double-click, Return, context menu)

@protocol FooAlbumGridActions <NSObject>
- (void)albumGridActivateIndex:(NSInteger)index;
- (NSMenu*)albumGridMenuForIndex:(NSInteger)index;
@end

@interface FooAlbumGridCollectionView : NSCollectionView
@property(nonatomic, weak) id<FooAlbumGridActions> actions;
@end

@implementation FooAlbumGridCollectionView
- (NSIndexPath*)indexPathForEvent:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    return [self indexPathForItemAtPoint:p];
}
- (void)keyDown:(NSEvent*)event {
    // Return or keypad Enter plays the selected album
    if (event.keyCode == 36 || event.keyCode == 76) {
        NSIndexPath* ip = self.selectionIndexPaths.anyObject;
        if (ip) {
            [_actions albumGridActivateIndex:ip.item];
            return;
        }
    }
    [super keyDown:event];
}
- (NSMenu*)menuForEvent:(NSEvent*)event {
    NSIndexPath* ip = [self indexPathForEvent:event];
    if (ip) self.selectionIndexPaths = [NSSet setWithObject:ip];
    return [_actions albumGridMenuForIndex:ip ? ip.item : -1];
}
@end

// ============================================================================
#pragma mark - View controller

@interface FooAlbumGridViewController
    : NSViewController <NSCollectionViewDataSource, NSCollectionViewDelegate, FooAlbumGridActions>
- (instancetype)initWithParams:(NSDictionary*)params;
- (void)scheduleReload;
@end

namespace {
class LibraryWatcher : public library_callback_v2_dynamic_impl_base {
public:
    __weak FooAlbumGridViewController* owner = nil;
    void on_items_added(metadb_handle_list_cref) override { poke(); }
    void on_items_removed(metadb_handle_list_cref) override { poke(); }
    void on_items_modified_v2(metadb_handle_list_cref, metadb_io_callback_v2_data&) override { poke(); }
    void on_library_initialized() override { poke(); }

private:
    void poke() {
        FooAlbumGridViewController* o = owner;
        [o scheduleReload];
    }
};
}  // namespace

@implementation FooAlbumGridViewController {
    NSDictionary* _params;
    CGFloat _minTile;
    CGFloat _thumbPixels;
    NSString* _playlistName;
    pfc::string8 _sortSpec;
    pfc::string8 _groupSpec;

    NSArray<FooAlbumGridAlbum*>* _allAlbums;
    NSArray<FooAlbumGridAlbum*>* _shownAlbums;
    NSString* _filter;

    NSCache<NSString*, NSImage*>* _artCache;
    NSMutableSet<NSString*>* _noArt;
    NSMutableDictionary<NSString*, NSOperation*>* _pending;
    NSOperationQueue* _artQueue;
    std::shared_ptr<abort_callback_impl> _abort;

    std::unique_ptr<LibraryWatcher> _watcher;
    BOOL _reloadScheduled;

    NSSearchField* _search;
    NSTextField* _countLabel;
    NSScrollView* _scroll;
    FooAlbumGridCollectionView* _collection;
    NSCollectionViewFlowLayout* _layout;
    NSStackView* _emptyState;
    NSTextField* _emptyLabel;
    NSButton* _emptyButton;
}

- (instancetype)initWithParams:(NSDictionary*)params {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _params = [params isKindOfClass:[NSDictionary class]] ? params : @{};

        CGFloat size = [self param:@"size"].doubleValue;
        _minTile = size > 0 ? MIN(MAX(size, 80), 400) : 160;
        // Tiles grow up to ~2x the minimum to fill the row; decode covers at that size for Retina.
        _thumbPixels = ceil(_minTile * 1.6 * 2);

        NSString* pl = [self param:@"playlist"];
        _playlistName = pl.length ? pl : @"Album Grid";
        NSString* sort = [self param:@"sort"];
        _sortSpec = sort.length ? sort.UTF8String : kDefaultSort;
        NSString* group = [self param:@"group"];
        _groupSpec = group.length ? group.UTF8String : kDefaultGroup;

        _allAlbums = @[];
        _shownAlbums = @[];
        _filter = @"";
        _artCache = [NSCache new];
        _artCache.totalCostLimit = 300 * 1024 * 1024;
        _noArt = [NSMutableSet new];
        _pending = [NSMutableDictionary new];
        _artQueue = [NSOperationQueue new];
        _artQueue.name = @"foo_album_grid art loader";
        _artQueue.maxConcurrentOperationCount = 3;
        _artQueue.qualityOfService = NSQualityOfServiceUserInitiated;
        _abort = std::make_shared<abort_callback_impl>();
    }
    return self;
}

- (NSString*)param:(NSString*)name {
    id v = _params[name] ?: _params[name.lowercaseString];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

- (void)dealloc {
    _abort->abort();
    [_artQueue cancelAllOperations];
    _watcher.reset();
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// ---------------------------------------------------------------------------
#pragma mark View setup

- (void)loadView {
    NSView* root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 600, 400)];

    _search = [NSSearchField new];
    _search.translatesAutoresizingMaskIntoConstraints = NO;
    _search.placeholderString = @"Search albums";
    _search.target = self;
    _search.action = @selector(searchChanged:);

    _countLabel = [NSTextField labelWithString:@""];
    _countLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _countLabel.font = [NSFont systemFontOfSize:11];
    _countLabel.textColor = [NSColor secondaryLabelColor];
    _countLabel.alignment = NSTextAlignmentRight;
    [_countLabel setContentHuggingPriority:NSLayoutPriorityRequired
                            forOrientation:NSLayoutConstraintOrientationHorizontal];

    _layout = [NSCollectionViewFlowLayout new];
    _layout.itemSize = NSMakeSize(_minTile, _minTile + kLabelBlock);
    _layout.minimumInteritemSpacing = kSpacing;
    _layout.minimumLineSpacing = kSpacing;
    _layout.sectionInset = NSEdgeInsetsMake(kInset / 2, kInset, kInset, kInset);

    _collection = [[FooAlbumGridCollectionView alloc] initWithFrame:NSZeroRect];
    _collection.collectionViewLayout = _layout;
    _collection.dataSource = self;
    _collection.delegate = self;
    _collection.actions = self;
    _collection.selectable = YES;
    _collection.allowsMultipleSelection = NO;
    _collection.backgroundColors = @[ [NSColor controlBackgroundColor] ];
    [_collection registerClass:[FooAlbumGridItem class] forItemWithIdentifier:kItemIdentifier];

    // Double-click plays an album. delaysPrimaryMouseButtonEvents=NO keeps normal clicks and selection working.
    NSClickGestureRecognizer* doubleClick = [[NSClickGestureRecognizer alloc] initWithTarget:self
                                                                                      action:@selector(collectionDoubleClicked:)];
    doubleClick.numberOfClicksRequired = 2;
    doubleClick.delaysPrimaryMouseButtonEvents = NO;
    [_collection addGestureRecognizer:doubleClick];

    _scroll = [NSScrollView new];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.documentView = _collection;
    _scroll.hasVerticalScroller = YES;
    _scroll.autohidesScrollers = YES;
    _scroll.drawsBackground = NO;
    _scroll.contentView.postsFrameChangedNotifications = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(clipViewFrameChanged:)
                                                 name:NSViewFrameDidChangeNotification
                                               object:_scroll.contentView];

    _emptyLabel = [NSTextField wrappingLabelWithString:@""];
    _emptyLabel.alignment = NSTextAlignmentCenter;
    _emptyLabel.textColor = [NSColor secondaryLabelColor];
    _emptyButton = [NSButton buttonWithTitle:@"Media Library Preferences…"
                                      target:self
                                      action:@selector(openLibraryPreferences:)];
    _emptyState = [NSStackView stackViewWithViews:@[ _emptyLabel, _emptyButton ]];
    _emptyState.orientation = NSUserInterfaceLayoutOrientationVertical;
    _emptyState.spacing = 10;
    _emptyState.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyState.hidden = YES;

    [root addSubview:_search];
    [root addSubview:_countLabel];
    [root addSubview:_scroll];
    [root addSubview:_emptyState];

    [NSLayoutConstraint activateConstraints:@[
        [_search.topAnchor constraintEqualToAnchor:root.topAnchor constant:8],
        [_search.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:kInset],
        [_search.widthAnchor constraintLessThanOrEqualToConstant:280],
        [_countLabel.centerYAnchor constraintEqualToAnchor:_search.centerYAnchor],
        [_countLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:_search.trailingAnchor constant:12],
        [_countLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-kInset],
        [_scroll.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:8],
        [_scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [_emptyState.centerXAnchor constraintEqualToAnchor:_scroll.centerXAnchor],
        [_emptyState.centerYAnchor constraintEqualToAnchor:_scroll.centerYAnchor],
        [_emptyState.widthAnchor constraintLessThanOrEqualToAnchor:_scroll.widthAnchor constant:-40],
        [_emptyLabel.widthAnchor constraintLessThanOrEqualToConstant:320],
    ]];
    NSLayoutConstraint* searchWidth = [_search.widthAnchor constraintEqualToConstant:280];
    searchWidth.priority = NSLayoutPriorityDefaultHigh;
    searchWidth.active = YES;

    self.view = root;

    _watcher = std::make_unique<LibraryWatcher>();
    _watcher->owner = self;
    if (library_manager_v4::get()->is_initialized()) {
        [self reloadLibrary];
    } else {
        [self showEmptyState:@"Loading Media Library…" button:NO];
    }
}

- (void)clipViewFrameChanged:(NSNotification*)note {
    [self updateTileSize];
}

- (void)viewDidLayout {
    [super viewDidLayout];
    [self updateTileSize];
}

// Spread tiles so each row fills the width exactly, like Music's album grid.
- (void)updateTileSize {
    CGFloat width = _scroll.contentView.bounds.size.width;
    if (width <= 0) return;
    CGFloat avail = width - kInset * 2;
    NSInteger cols = MAX(1, (NSInteger)floor((avail + kSpacing) / (_minTile + kSpacing)));
    CGFloat tile = floor((avail - kSpacing * (cols - 1)) / cols);
    tile = MAX(tile, 40);
    NSSize size = NSMakeSize(tile, tile + kLabelBlock);
    if (!NSEqualSizes(_layout.itemSize, size)) {
        _layout.itemSize = size;
        [_layout invalidateLayout];
    }
}

- (void)showEmptyState:(NSString*)message button:(BOOL)button {
    _emptyLabel.stringValue = message ?: @"";
    _emptyButton.hidden = !button;
    _emptyState.hidden = (message == nil);
}

// ---------------------------------------------------------------------------
#pragma mark Library

- (void)scheduleReload {
    if (_reloadScheduled) return;
    _reloadScheduled = YES;
    __weak FooAlbumGridViewController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf reloadLibrary];
    });
}

- (void)reloadLibrary {
    _reloadScheduled = NO;
    auto lm = library_manager::get();

    metadb_handle_list items;
    lm->get_all_items(items);

    auto compiler = titleformat_compiler::get();
    titleformat_object::ptr sortScript, groupScript, titleScript, artistScript, yearScript;
    compiler->compile_safe(sortScript, _sortSpec);
    compiler->compile_safe(groupScript, _groupSpec);
    compiler->compile_safe(titleScript, kTitleFormat);
    compiler->compile_safe(artistScript, kArtistFormat);
    compiler->compile_safe(yearScript, kYearFormat);

    metadb_handle_list_helper::sort_by_format(items, sortScript, nullptr);

    NSMutableArray<FooAlbumGridAlbum*>* albums = [NSMutableArray new];
    NSMutableDictionary<NSString*, FooAlbumGridAlbum*>* byKey = [NSMutableDictionary new];
    pfc::string8 buf;
    const size_t count = items.get_count();
    for (size_t i = 0; i < count; ++i) {
        const metadb_handle_ptr& track = items[i];
        track->format_title(nullptr, buf, groupScript, nullptr);
        NSString* key = toNS(buf);
        FooAlbumGridAlbum* album = byKey[key];
        if (!album) {
            album = [FooAlbumGridAlbum new];
            album.key = key;
            track->format_title(nullptr, buf, titleScript, nullptr);
            album.title = toNS(buf);
            track->format_title(nullptr, buf, artistScript, nullptr);
            album.artist = toNS(buf);
            track->format_title(nullptr, buf, yearScript, nullptr);
            album.year = toNS(buf);
            album.searchText = [NSString stringWithFormat:@"%@ %@ %@", album.title, album.artist, album.year];
            byKey[key] = album;
            [albums addObject:album];
        }
        album->_tracks.add_item(track);
    }

    if ([self sameAlbumsAs:albums]) {
        // Only track details changed (play counts, ratings...): keep the grid as it is.
        for (NSUInteger i = 0; i < albums.count; ++i) _allAlbums[i]->_tracks = albums[i]->_tracks;
        return;
    }

    _allAlbums = albums;
    [self applyFilter];

    if (albums.count == 0) {
        if (lm->is_library_enabled()) {
            [self showEmptyState:@"Your Media Library is empty." button:YES];
        } else {
            [self showEmptyState:@"The album grid shows your Media Library. Add a music folder to get started."
                          button:YES];
        }
    }
}

- (BOOL)sameAlbumsAs:(NSArray<FooAlbumGridAlbum*>*)albums {
    if (albums.count != _allAlbums.count || albums.count == 0) return NO;
    for (NSUInteger i = 0; i < albums.count; ++i) {
        FooAlbumGridAlbum* a = albums[i];
        FooAlbumGridAlbum* b = _allAlbums[i];
        if (![a.key isEqualToString:b.key] || ![a.title isEqualToString:b.title] ||
            ![a.artist isEqualToString:b.artist])
            return NO;
    }
    return YES;
}

- (void)searchChanged:(id)sender {
    _filter = [_search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    [self applyFilter];
}

- (void)applyFilter {
    if (_filter.length == 0) {
        _shownAlbums = _allAlbums;
    } else {
        NSArray<NSString*>* words = [_filter componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSMutableArray* shown = [NSMutableArray new];
        NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
        for (FooAlbumGridAlbum* a in _allAlbums) {
            BOOL match = YES;
            for (NSString* w in words) {
                if (w.length && [a.searchText rangeOfString:w options:opts].location == NSNotFound) {
                    match = NO;
                    break;
                }
            }
            if (match) [shown addObject:a];
        }
        _shownAlbums = shown;
    }

    NSUInteger n = _shownAlbums.count;
    _countLabel.stringValue = n == 1 ? @"1 album" : [NSString stringWithFormat:@"%lu albums", (unsigned long)n];
    if (n == 0 && _allAlbums.count > 0) {
        [self showEmptyState:@"No matching albums." button:NO];
    } else {
        [self showEmptyState:nil button:NO];
    }
    [_collection reloadData];
}

// ---------------------------------------------------------------------------
#pragma mark Collection view data source / delegate

- (NSInteger)collectionView:(NSCollectionView*)cv numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_shownAlbums.count;
}

- (NSCollectionViewItem*)collectionView:(NSCollectionView*)cv
    itemForRepresentedObjectAtIndexPath:(NSIndexPath*)indexPath {
    FooAlbumGridItem* item = [cv makeItemWithIdentifier:kItemIdentifier forIndexPath:indexPath];
    FooAlbumGridAlbum* album = _shownAlbums[indexPath.item];
    item.album = album;
    item.titleLabel.stringValue = album.title.length ? album.title : @"Unknown Album";
    item.artistLabel.stringValue = album.artist.length ? album.artist : @"Unknown Artist";
    item.view.toolTip = album.year.length ? [NSString stringWithFormat:@"%@ — %@ (%@)", album.artist, album.title, album.year]
                                          : [NSString stringWithFormat:@"%@ — %@", album.artist, album.title];
    NSImage* art = [_artCache objectForKey:album.key];
    item.cover.image = art;
    if (!art) [self requestArtFor:album];
    return item;
}

- (void)collectionView:(NSCollectionView*)cv
    didEndDisplayingItem:(NSCollectionViewItem*)item
    forRepresentedObjectAtIndexPath:(NSIndexPath*)indexPath {
    // Scrolled past before its cover loaded: drop the queued load.
    NSString* key = ((FooAlbumGridItem*)item).album.key;
    if (!key) return;
    NSOperation* op = _pending[key];
    if (op && !op.isExecuting) {
        [op cancel];
        [_pending removeObjectForKey:key];
    }
}

// ---------------------------------------------------------------------------
#pragma mark Album art

- (void)requestArtFor:(FooAlbumGridAlbum*)album {
    NSString* key = album.key;
    if (!key || _pending[key] || [_noArt containsObject:key]) return;
    if (album->_tracks.get_count() == 0) return;

    metadb_handle_list first;
    first.add_item(album->_tracks[0]);
    std::shared_ptr<abort_callback_impl> abort = _abort;
    const CGFloat maxPixels = _thumbPixels;
    __weak FooAlbumGridViewController* weakSelf = self;

    NSBlockOperation* op = [NSBlockOperation new];
    __weak NSBlockOperation* weakOp = op;
    [op addExecutionBlock:^{
        if (weakOp.isCancelled || abort->is_aborting()) return;
        NSImage* image = nil;
        NSUInteger cost = 0;
        try {
            pfc::list_t<GUID> ids;
            ids.add_item(album_art_ids::cover_front);
            auto extractor = album_art_manager_v2::get()->open(first, ids, *abort);
            album_art_data::ptr data;
            if (extractor->query(album_art_ids::cover_front, data, *abort) && data.is_valid() && data->get_size() > 0) {
                image = makeThumbnail(data->get_ptr(), data->get_size(), maxPixels, &cost);
            }
        } catch (...) {
            // No art, unreadable file, or aborted: show the placeholder.
        }
        if (abort->is_aborting()) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf artLoaded:image cost:cost forKey:key];
        });
    }];
    _pending[key] = op;
    [_artQueue addOperation:op];
}

- (void)artLoaded:(NSImage*)image cost:(NSUInteger)cost forKey:(NSString*)key {
    [_pending removeObjectForKey:key];
    if (image) {
        [_artCache setObject:image forKey:key cost:cost];
    } else {
        [_noArt addObject:key];
    }
    for (NSCollectionViewItem* v in _collection.visibleItems) {
        FooAlbumGridItem* item = (FooAlbumGridItem*)v;
        if ([item.album.key isEqualToString:key]) item.cover.image = image;
    }
}

// ---------------------------------------------------------------------------
#pragma mark Actions

- (FooAlbumGridAlbum*)albumAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_shownAlbums.count) return nil;
    return _shownAlbums[index];
}

- (void)collectionDoubleClicked:(NSClickGestureRecognizer*)gesture {
    if (gesture.state != NSGestureRecognizerStateEnded) return;
    NSIndexPath* ip = [_collection indexPathForItemAtPoint:[gesture locationInView:_collection]];
    if (!ip) return;
    _collection.selectionIndexPaths = [NSSet setWithObject:ip];
    [self albumGridActivateIndex:ip.item];
}

- (void)albumGridActivateIndex:(NSInteger)index {
    FooAlbumGridAlbum* album = [self albumAtIndex:index];
    if (album) [self playAlbum:album];
}

- (void)playAlbum:(FooAlbumGridAlbum*)album {
    if (album->_tracks.get_count() == 0) return;
    auto pm = playlist_manager::get();
    const size_t idx = [self playlistAtTop:pm];
    if (idx == SIZE_MAX) return;
    pm->playlist_clear(idx);
    pm->playlist_add_items(idx, album->_tracks, bit_array_false());
    pm->set_active_playlist(idx);
    pm->set_playing_playlist(idx);
    pm->playlist_set_focus_item(idx, 0);
    pm->playlist_execute_default_action(idx, 0);
    FB2K_console_formatter() << "Album Grid: playing \"" << album.title.UTF8String << "\" ("
                             << album->_tracks.get_count() << " tracks)";
}

// Finds the grid's playlist (creating it if needed) and keeps it first in the playlist list.
- (size_t)playlistAtTop:(playlist_manager::ptr)pm {
    const char* name = _playlistName.UTF8String;
    size_t idx = pm->find_playlist(name);
    if (idx == SIZE_MAX) return pm->create_playlist(name, strlen(name), 0);
    if (idx != 0) {
        // reorder() takes, for each new position, the old index of the playlist that goes there.
        const size_t count = pm->get_playlist_count();
        std::vector<size_t> order;
        order.reserve(count);
        order.push_back(idx);
        for (size_t i = 0; i < count; ++i)
            if (i != idx) order.push_back(i);
        if (pm->reorder(order.data(), count)) idx = 0;
    }
    return idx;
}

- (NSMenu*)albumGridMenuForIndex:(NSInteger)index {
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Album Grid"];
    FooAlbumGridAlbum* album = [self albumAtIndex:index];
    if (album) {
        [self addItem:@"Play" action:@selector(menuPlay:) album:album to:menu];
        [self addItem:@"Add to Current Playlist" action:@selector(menuAddToActive:) album:album to:menu];
        [self addItem:@"Send to New Playlist" action:@selector(menuNewPlaylist:) album:album to:menu];
        [menu addItem:[NSMenuItem separatorItem]];
    }
    [self addItem:@"Reload Library" action:@selector(menuReload:) album:nil to:menu];
    [self addItem:@"Media Library Preferences…" action:@selector(openLibraryPreferences:) album:nil to:menu];
    return menu;
}

- (void)addItem:(NSString*)title action:(SEL)action album:(FooAlbumGridAlbum*)album to:(NSMenu*)menu {
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.representedObject = album;
    [menu addItem:item];
}

- (void)menuPlay:(NSMenuItem*)sender {
    if (FooAlbumGridAlbum* a = sender.representedObject) [self playAlbum:a];
}

- (void)menuAddToActive:(NSMenuItem*)sender {
    FooAlbumGridAlbum* a = sender.representedObject;
    if (!a) return;
    playlist_manager::get()->activeplaylist_add_items(a->_tracks, bit_array_false());
}

- (void)menuNewPlaylist:(NSMenuItem*)sender {
    FooAlbumGridAlbum* a = sender.representedObject;
    if (!a) return;
    auto pm = playlist_manager::get();
    NSString* name = a.title.length ? a.title : @"New Playlist";
    const char* utf8 = name.UTF8String;
    const size_t idx = pm->create_playlist(utf8, strlen(utf8), SIZE_MAX);
    if (idx == SIZE_MAX) return;
    pm->playlist_add_items(idx, a->_tracks, bit_array_false());
    pm->set_active_playlist(idx);
}

- (void)menuReload:(id)sender {
    [_artCache removeAllObjects];
    [_noArt removeAllObjects];
    _allAlbums = @[];  // force a full refresh
    [self reloadLibrary];
}

- (void)openLibraryPreferences:(id)sender {
    library_manager::get()->show_preferences();
}
@end

// ============================================================================
#pragma mark - Registration with foobar2000

namespace {
// {6B1F5C2E-8E4A-4D71-9C3B-2F7A1D9E4B60}
constexpr GUID guid_album_grid_element = {0x6b1f5c2e, 0x8e4a, 0x4d71, {0x9c, 0x3b, 0x2f, 0x7a, 0x1d, 0x9e, 0x4b, 0x60}};

class album_grid_ui_element : public ui_element_mac {
public:
    service_ptr instantiate(service_ptr arg) override {
        NSDictionary* params = arg.is_valid() ? fb2k::unwrapNSObject(arg) : nil;
        FooAlbumGridViewController* controller = [[FooAlbumGridViewController alloc] initWithParams:params];
        return fb2k::wrapNSObject(controller);
    }
    bool match_name(const char* name) override {
        return pfc::stricmp_ascii(name, "album-grid") == 0 || pfc::stricmp_ascii(name, "Album Grid") == 0 ||
               pfc::stricmp_ascii(name, "albumgrid") == 0;
    }
    fb2k::stringRef get_name() override { return fb2k::makeString("Album Grid"); }
    GUID get_guid() override { return guid_album_grid_element; }
};

FB2K_SERVICE_FACTORY(album_grid_ui_element);
}  // namespace
