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
NSString* const kDetailIdentifier = @"FooAlbumGridDetailItem";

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
#pragma mark - Track panel (opens under an album's row)

@protocol FooAlbumGridActions <NSObject>
- (void)albumGridActivateIndex:(NSInteger)index;
- (void)albumGridToggleIndex:(NSInteger)index;
- (void)albumGridCollapse;
- (NSMenu*)albumGridMenuForIndex:(NSInteger)index;
- (void)albumGridPlayAlbum:(FooAlbumGridAlbum*)album fromTrack:(NSInteger)track;
@end

// One row of the track list: number, title, track artist (empty when it matches the album artist), length.
@interface FooAlbumGridTrackRow : NSObject
@property(nonatomic, copy) NSString* number;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* artist;
@property(nonatomic, copy) NSString* length;
@end
@implementation FooAlbumGridTrackRow
@end

// Rounded, lightly tinted background for the panel.
@interface FooAlbumGridPanelView : NSView
@end
@implementation FooAlbumGridPanelView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
        self.layer.cornerRadius = 10;
    }
    return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    self.layer.backgroundColor = [[NSColor labelColor] colorWithAlphaComponent:0.06].CGColor;
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
@end

// The track list's scroll view: passes the scroll wheel on to the grid when the whole list already fits.
@interface FooAlbumGridInnerScrollView : NSScrollView
@end
@implementation FooAlbumGridInnerScrollView
- (void)scrollWheel:(NSEvent*)event {
    const CGFloat docHeight = NSHeight(self.documentView.frame);
    const CGFloat visible = NSHeight(self.contentView.bounds);
    if (docHeight <= visible + 1) {
        [self.nextResponder scrollWheel:event];
    } else {
        [super scrollWheel:event];
    }
}
@end

constexpr CGFloat kPanelPadding = 20;
constexpr CGFloat kTrackRowHeight = 22;
constexpr CGFloat kPanelHeaderHeight = 64;  // title + subtitle above the track list
constexpr CGFloat kPanelMaxHeight = 520;

@interface FooAlbumGridDetailItem : NSCollectionViewItem <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, weak) id<FooAlbumGridActions> actions;
@property(nonatomic, strong, readonly) FooAlbumGridAlbum* album;
@property(nonatomic, strong, readonly) FooAlbumGridCoverView* cover;
- (void)showAlbum:(FooAlbumGridAlbum*)album
             rows:(NSArray<FooAlbumGridTrackRow*>*)rows
         subtitle:(NSString*)subtitle
        coverSize:(CGFloat)coverSize;
@end

@implementation FooAlbumGridDetailItem {
    NSArray<FooAlbumGridTrackRow*>* _rows;
    NSTextField* _titleLabel;
    NSTextField* _subtitleLabel;
    NSTableView* _table;
    NSLayoutConstraint* _coverWidth;
}

- (void)loadView {
    FooAlbumGridPanelView* panel = [[FooAlbumGridPanelView alloc] initWithFrame:NSMakeRect(0, 0, 600, 300)];

    _cover = [[FooAlbumGridCoverView alloc] initWithFrame:NSZeroRect];
    _cover.translatesAutoresizingMaskIntoConstraints = NO;

    _titleLabel = [NSTextField labelWithString:@""];
    _titleLabel.font = [NSFont systemFontOfSize:20 weight:NSFontWeightBold];
    _subtitleLabel = [NSTextField labelWithString:@""];
    _subtitleLabel.font = [NSFont systemFontOfSize:12];
    _subtitleLabel.textColor = [NSColor secondaryLabelColor];
    for (NSTextField* f in @[ _titleLabel, _subtitleLabel ]) {
        f.translatesAutoresizingMaskIntoConstraints = NO;
        f.lineBreakMode = NSLineBreakByTruncatingTail;
        f.maximumNumberOfLines = 1;
        [f setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    }

    NSImage* xmark = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Close"];
    NSButton* close = [NSButton buttonWithImage:xmark ?: [NSImage new] target:self action:@selector(closePanel:)];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    close.bordered = NO;
    close.contentTintColor = [NSColor tertiaryLabelColor];
    close.toolTip = @"Close (Esc)";

    _table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _table.headerView = nil;
    _table.rowHeight = kTrackRowHeight;
    _table.intercellSpacing = NSMakeSize(8, 0);
    _table.backgroundColor = [NSColor clearColor];
    _table.usesAlternatingRowBackgroundColors = NO;
    _table.style = NSTableViewStylePlain;
    _table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    _table.allowsMultipleSelection = NO;
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(trackDoubleClicked:);

    NSTableColumn* num = [[NSTableColumn alloc] initWithIdentifier:@"num"];
    num.width = 34;
    num.resizingMask = NSTableColumnNoResizing;
    NSTableColumn* title = [[NSTableColumn alloc] initWithIdentifier:@"title"];
    title.width = 300;
    title.resizingMask = NSTableColumnAutoresizingMask;
    NSTableColumn* time = [[NSTableColumn alloc] initWithIdentifier:@"time"];
    time.width = 52;
    time.resizingMask = NSTableColumnNoResizing;
    [_table addTableColumn:num];
    [_table addTableColumn:title];
    [_table addTableColumn:time];

    NSScrollView* tableScroll = [FooAlbumGridInnerScrollView new];
    tableScroll.translatesAutoresizingMaskIntoConstraints = NO;
    tableScroll.documentView = _table;
    tableScroll.hasVerticalScroller = YES;
    tableScroll.autohidesScrollers = YES;
    tableScroll.drawsBackground = NO;

    [panel addSubview:_cover];
    [panel addSubview:_titleLabel];
    [panel addSubview:_subtitleLabel];
    [panel addSubview:close];
    [panel addSubview:tableScroll];

    _coverWidth = [_cover.widthAnchor constraintEqualToConstant:220];
    [NSLayoutConstraint activateConstraints:@[
        _coverWidth,
        [_cover.heightAnchor constraintEqualToAnchor:_cover.widthAnchor],
        [_cover.topAnchor constraintEqualToAnchor:panel.topAnchor constant:kPanelPadding],
        [_cover.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:kPanelPadding],

        [close.topAnchor constraintEqualToAnchor:panel.topAnchor constant:12],
        [close.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-12],

        [_titleLabel.topAnchor constraintEqualToAnchor:panel.topAnchor constant:kPanelPadding - 2],
        [_titleLabel.leadingAnchor constraintEqualToAnchor:_cover.trailingAnchor constant:kPanelPadding],
        [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:close.leadingAnchor constant:-8],
        [_subtitleLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
        [_subtitleLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
        [_subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:panel.trailingAnchor constant:-kPanelPadding],

        [tableScroll.topAnchor constraintEqualToAnchor:panel.topAnchor constant:kPanelHeaderHeight],
        [tableScroll.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor constant:-4],
        [tableScroll.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-kPanelPadding],
        [tableScroll.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-kPanelPadding + 4],
    ]];
    self.view = panel;
}

- (void)showAlbum:(FooAlbumGridAlbum*)album
             rows:(NSArray<FooAlbumGridTrackRow*>*)rows
         subtitle:(NSString*)subtitle
        coverSize:(CGFloat)coverSize {
    (void)self.view;  // make sure the views exist
    _album = album;
    _rows = rows ?: @[];
    _titleLabel.stringValue = album.title.length ? album.title : @"Unknown Album";
    _subtitleLabel.stringValue = subtitle ?: @"";
    _coverWidth.constant = coverSize;
    [_table reloadData];
    [_table deselectAll:nil];
    [_table scrollRowToVisible:0];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _album = nil;
    _cover.image = nil;
}

- (void)closePanel:(id)sender {
    [_actions albumGridCollapse];
}

- (void)trackDoubleClicked:(id)sender {
    NSInteger row = _table.clickedRow;
    if (row >= 0 && _album) [_actions albumGridPlayAlbum:_album fromTrack:row];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
    return (NSInteger)_rows.count;
}

- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)column row:(NSInteger)row {
    NSTableCellView* view = [tableView makeViewWithIdentifier:column.identifier owner:self];
    if (!view) {
        view = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, column.width, kTrackRowHeight)];
        view.identifier = column.identifier;
        NSTextField* f = [NSTextField labelWithString:@""];
        f.translatesAutoresizingMaskIntoConstraints = NO;
        f.lineBreakMode = NSLineBreakByTruncatingTail;
        f.font = [NSFont systemFontOfSize:13];
        if (![column.identifier isEqualToString:@"title"]) {
            f.alignment = NSTextAlignmentRight;
            f.textColor = [NSColor secondaryLabelColor];
            f.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
        }
        [f setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
        [view addSubview:f];
        view.textField = f;
        [NSLayoutConstraint activateConstraints:@[
            [f.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:2],
            [f.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-2],
            [f.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
        ]];
    }
    NSTextField* cell = view.textField;
    FooAlbumGridTrackRow* r = _rows[row];
    if ([column.identifier isEqualToString:@"num"]) {
        cell.stringValue = r.number;
    } else if ([column.identifier isEqualToString:@"time"]) {
        cell.stringValue = r.length;
    } else if (r.artist.length) {
        // Compilations: show the track artist after the title, dimmed.
        NSMutableAttributedString* s = [[NSMutableAttributedString alloc]
            initWithString:r.title
                attributes:@{NSForegroundColorAttributeName : [NSColor labelColor]}];
        [s appendAttributedString:[[NSAttributedString alloc]
                                      initWithString:[@"  " stringByAppendingString:r.artist]
                                          attributes:@{NSForegroundColorAttributeName : [NSColor secondaryLabelColor]}]];
        cell.attributedStringValue = s;
    } else {
        cell.stringValue = r.title;
    }
    return view;
}
@end

// ============================================================================
#pragma mark - Collection view (clicks, Return, Space, Esc, context menu)

@interface FooAlbumGridCollectionView : NSCollectionView
@property(nonatomic, weak) id<FooAlbumGridActions> actions;
@end

@implementation FooAlbumGridCollectionView
- (NSIndexPath*)indexPathForEvent:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    return [self indexPathForItemAtPoint:p];
}
- (void)keyDown:(NSEvent*)event {
    NSIndexPath* ip = self.selectionIndexPaths.anyObject;
    switch (event.keyCode) {
        case 36:  // Return
        case 76:  // keypad Enter: play the selected album
            if (ip) {
                [_actions albumGridActivateIndex:ip.item];
                return;
            }
            break;
        case 49:  // Space: open or close the selected album's tracks
            if (ip) {
                [_actions albumGridToggleIndex:ip.item];
                return;
            }
            break;
        case 53:  // Esc: close the track panel
            [_actions albumGridCollapse];
            return;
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
    : NSViewController <NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, FooAlbumGridActions>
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

    // Track panel: index into _shownAlbums of the open album (-1 = closed), and its rows.
    NSInteger _expanded;
    FooAlbumGridAlbum* _expandedAlbum;
    FooAlbumGridAlbum* _lastClickedAlbum;
    NSTimeInterval _lastClickTime;
    NSArray<FooAlbumGridTrackRow*>* _detailRows;
    NSString* _detailSubtitle;
    NSInteger _columns;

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
        _expanded = -1;
        _columns = 1;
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
    [_collection registerClass:[FooAlbumGridDetailItem class] forItemWithIdentifier:kDetailIdentifier];

    // A single click opens or closes an album's tracks.
    NSClickGestureRecognizer* singleClick = [[NSClickGestureRecognizer alloc] initWithTarget:self
                                                                                      action:@selector(collectionClicked:)];
    singleClick.delaysPrimaryMouseButtonEvents = NO;
    [_collection addGestureRecognizer:singleClick];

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
    const BOOL columnsChanged = (cols != _columns);
    _columns = cols;
    if (!NSEqualSizes(_layout.itemSize, size)) {
        _layout.itemSize = size;
        [_layout invalidateLayout];
    }
    if (columnsChanged && _expanded >= 0) {
        // The panel has to sit after the last tile of its album's row, which just moved.
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_collection reloadData];
        });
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

    if (_expandedAlbum) {
        FooAlbumGridAlbum* match = nil;
        for (FooAlbumGridAlbum* a in albums)
            if ([a.key isEqualToString:_expandedAlbum.key]) { match = a; break; }
        _expandedAlbum = match;
        if (!match) _expanded = -1;
        else [self buildDetailFor:match];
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

    if (_expanded >= 0) {
        FooAlbumGridAlbum* open = _expandedAlbum;
        const NSUInteger found = open ? [_shownAlbums indexOfObjectIdenticalTo:open] : NSNotFound;
        _expanded = found == NSNotFound ? -1 : (NSInteger)found;
        if (_expanded < 0) _expandedAlbum = nil;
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

// With the track panel open, the collection holds one extra item: the panel, placed right after
// the last tile in the open album's row. These map between collection items and albums.
- (NSInteger)detailItemIndex {
    if (_expanded < 0) return -1;
    NSInteger cols = MAX(_columns, 1);
    NSInteger rowEnd = (_expanded / cols + 1) * cols;
    return MIN(rowEnd, (NSInteger)_shownAlbums.count);
}

- (FooAlbumGridAlbum*)albumForItem:(NSInteger)item {
    NSInteger d = [self detailItemIndex];
    if (d >= 0 && item == d) return nil;
    NSInteger a = (d >= 0 && item > d) ? item - 1 : item;
    if (a < 0 || a >= (NSInteger)_shownAlbums.count) return nil;
    return _shownAlbums[a];
}

- (NSInteger)albumIndexForItem:(NSInteger)item {
    NSInteger d = [self detailItemIndex];
    if (d >= 0 && item == d) return -1;
    return (d >= 0 && item > d) ? item - 1 : item;
}

- (NSInteger)collectionView:(NSCollectionView*)cv numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_shownAlbums.count + (_expanded >= 0 ? 1 : 0);
}

- (CGFloat)panelCoverSize {
    CGFloat width = _scroll.contentView.bounds.size.width - kInset * 2;
    return width < 560 ? 140 : 220;
}

- (CGFloat)panelHeight {
    CGFloat cover = [self panelCoverSize] + kPanelPadding * 2;
    CGFloat list = kPanelHeaderHeight + _detailRows.count * kTrackRowHeight + kPanelPadding;
    return MIN(MAX(cover, list), kPanelMaxHeight);
}

- (NSSize)collectionView:(NSCollectionView*)cv
                  layout:(NSCollectionViewLayout*)layout
  sizeForItemAtIndexPath:(NSIndexPath*)indexPath {
    if (indexPath.item == [self detailItemIndex]) {
        CGFloat width = floor(_scroll.contentView.bounds.size.width - kInset * 2);
        return NSMakeSize(MAX(width, 100), [self panelHeight]);
    }
    return _layout.itemSize;
}

- (NSSet<NSIndexPath*>*)collectionView:(NSCollectionView*)cv
    shouldSelectItemsAtIndexPaths:(NSSet<NSIndexPath*>*)indexPaths {
    NSInteger d = [self detailItemIndex];
    NSMutableSet* ok = [NSMutableSet new];
    for (NSIndexPath* ip in indexPaths)
        if (ip.item != d) [ok addObject:ip];
    return ok;
}

- (NSCollectionViewItem*)collectionView:(NSCollectionView*)cv
    itemForRepresentedObjectAtIndexPath:(NSIndexPath*)indexPath {
    if (indexPath.item == [self detailItemIndex]) {
        FooAlbumGridDetailItem* panel = [cv makeItemWithIdentifier:kDetailIdentifier forIndexPath:indexPath];
        panel.actions = self;
        [panel showAlbum:_expandedAlbum rows:_detailRows subtitle:_detailSubtitle coverSize:[self panelCoverSize]];
        panel.cover.image = [_artCache objectForKey:_expandedAlbum.key];
        return panel;
    }
    FooAlbumGridItem* item = [cv makeItemWithIdentifier:kItemIdentifier forIndexPath:indexPath];
    FooAlbumGridAlbum* album = [self albumForItem:indexPath.item];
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
    if (![item isKindOfClass:[FooAlbumGridItem class]]) return;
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
        if ([v isKindOfClass:[FooAlbumGridItem class]]) {
            FooAlbumGridItem* item = (FooAlbumGridItem*)v;
            if ([item.album.key isEqualToString:key]) item.cover.image = image;
        } else if ([v isKindOfClass:[FooAlbumGridDetailItem class]]) {
            FooAlbumGridDetailItem* panel = (FooAlbumGridDetailItem*)v;
            if ([panel.album.key isEqualToString:key]) panel.cover.image = image;
        }
    }
}

// ---------------------------------------------------------------------------
#pragma mark Actions

- (FooAlbumGridAlbum*)albumAtIndex:(NSInteger)item {
    return [self albumForItem:item];
}

- (void)collectionClicked:(NSClickGestureRecognizer*)gesture {
    if (gesture.state != NSGestureRecognizerStateEnded) return;
    if (NSApp.currentEvent.clickCount > 1) return;  // the second click of a double-click plays instead
    NSIndexPath* ip = [_collection indexPathForItemAtPoint:[gesture locationInView:_collection]];
    if (!ip || ip.item == [self detailItemIndex]) return;
    _lastClickedAlbum = [self albumForItem:ip.item];
    _lastClickTime = NSDate.timeIntervalSinceReferenceDate;
    [self albumGridToggleIndex:ip.item];
}

- (void)albumGridToggleIndex:(NSInteger)item {
    NSInteger albumIndex = [self albumIndexForItem:item];
    if (albumIndex < 0) return;
    [self setExpanded:(albumIndex == _expanded ? -1 : albumIndex)];
}

- (void)albumGridCollapse {
    [self setExpanded:-1];
}

- (void)buildDetailFor:(FooAlbumGridAlbum*)album {
    auto compiler = titleformat_compiler::get();
    titleformat_object::ptr numScript, titleScript, artistScript, lengthScript;
    compiler->compile_safe(numScript, "$if($greater(%totaldiscs%,1),%discnumber%-,)$num(%tracknumber%,0)");
    compiler->compile_safe(titleScript, "%title%");
    compiler->compile_safe(artistScript, "%artist%");
    compiler->compile_safe(lengthScript, "%length%");

    NSMutableArray<FooAlbumGridTrackRow*>* rows = [NSMutableArray new];
    pfc::string8 buf;
    double total = 0;
    const size_t n = album->_tracks.get_count();
    for (size_t i = 0; i < n; ++i) {
        const metadb_handle_ptr& t = album->_tracks[i];
        FooAlbumGridTrackRow* r = [FooAlbumGridTrackRow new];
        t->format_title(nullptr, buf, numScript, nullptr);
        r.number = toNS(buf);
        t->format_title(nullptr, buf, titleScript, nullptr);
        r.title = toNS(buf);
        t->format_title(nullptr, buf, artistScript, nullptr);
        NSString* artist = toNS(buf);
        r.artist = [artist caseInsensitiveCompare:album.artist] == NSOrderedSame ? @"" : artist;
        t->format_title(nullptr, buf, lengthScript, nullptr);
        r.length = toNS(buf);
        const double len = t->get_length();
        if (len > 0) total += len;
        [rows addObject:r];
    }

    NSMutableArray<NSString*>* parts = [NSMutableArray new];
    if (album.artist.length) [parts addObject:album.artist];
    if (album.year.length) [parts addObject:album.year];
    NSString* songs = n == 1 ? @"1 song" : [NSString stringWithFormat:@"%lu songs", (unsigned long)n];
    const long minutes = lround(total / 60.0);
    if (minutes >= 60) {
        songs = [songs stringByAppendingFormat:@", %ld hr %ld min", minutes / 60, minutes % 60];
    } else if (minutes > 0) {
        songs = [songs stringByAppendingFormat:@", %ld min", minutes];
    }
    [parts addObject:songs];

    _detailRows = rows;
    _detailSubtitle = [parts componentsJoinedByString:@" · "];
}

// Opens the track panel for _shownAlbums[albumIndex], or closes it with -1.
- (void)setExpanded:(NSInteger)albumIndex {
    if (albumIndex == _expanded) return;
    const NSInteger oldPanel = [self detailItemIndex];

    _expanded = albumIndex;
    _expandedAlbum = albumIndex >= 0 ? _shownAlbums[albumIndex] : nil;
    if (_expandedAlbum) [self buildDetailFor:_expandedAlbum];
    const NSInteger newPanel = [self detailItemIndex];

    __weak FooAlbumGridViewController* weakSelf = self;
    if (oldPanel >= 0 && newPanel == oldPanel) {
        // Another album in the same row: refill the panel where it is.
        [_collection reloadItemsAtIndexPaths:[NSSet setWithObject:[NSIndexPath indexPathForItem:newPanel inSection:0]]];
        [_layout invalidateLayout];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf revealPanel]; });
    } else {
        [_collection.animator performBatchUpdates:^{
            if (oldPanel >= 0)
                [self->_collection deleteItemsAtIndexPaths:[NSSet setWithObject:[NSIndexPath indexPathForItem:oldPanel inSection:0]]];
            if (newPanel >= 0)
                [self->_collection insertItemsAtIndexPaths:[NSSet setWithObject:[NSIndexPath indexPathForItem:newPanel inSection:0]]];
        } completionHandler:^(BOOL finished) {
            [weakSelf revealPanel];
        }];
    }
}

// Selects the open album and scrolls so its row and the panel under it are visible.
- (void)revealPanel {
    const NSInteger panel = [self detailItemIndex];
    if (panel < 0) return;
    NSIndexPath* albumIP = [NSIndexPath indexPathForItem:_expanded inSection:0];
    NSIndexPath* panelIP = [NSIndexPath indexPathForItem:panel inSection:0];
    _collection.selectionIndexPaths = [NSSet setWithObject:albumIP];
    NSCollectionViewLayoutAttributes* a = [_layout layoutAttributesForItemAtIndexPath:albumIP];
    NSCollectionViewLayoutAttributes* p = [_layout layoutAttributesForItemAtIndexPath:panelIP];
    if (a && p) {
        NSRect r = NSUnionRect(a.frame, p.frame);
        [_collection scrollRectToVisible:NSInsetRect(r, 0, -kSpacing / 2)];
    }
}

- (void)albumGridPlayAlbum:(FooAlbumGridAlbum*)album fromTrack:(NSInteger)track {
    [self playAlbum:album fromTrack:track];
}

- (void)collectionDoubleClicked:(NSClickGestureRecognizer*)gesture {
    if (gesture.state != NSGestureRecognizerStateEnded) return;
    NSIndexPath* hit = [_collection indexPathForItemAtPoint:[gesture locationInView:_collection]];
    if (hit && hit.item == [self detailItemIndex]) return;  // the track list handles its own double-clicks
    // The first click may have opened a panel and moved the tiles, so play the album that click hit.
    const NSTimeInterval since = NSDate.timeIntervalSinceReferenceDate - _lastClickTime;
    if (_lastClickedAlbum && since <= NSEvent.doubleClickInterval + 0.2) {
        FooAlbumGridAlbum* album = _lastClickedAlbum;
        _lastClickedAlbum = nil;
        [self playAlbum:album];
        return;
    }
    if (hit) [self albumGridActivateIndex:hit.item];
}

- (void)albumGridActivateIndex:(NSInteger)index {
    FooAlbumGridAlbum* album = [self albumAtIndex:index];
    if (album) [self playAlbum:album];
}

- (void)playAlbum:(FooAlbumGridAlbum*)album {
    [self playAlbum:album fromTrack:0];
}

- (void)playAlbum:(FooAlbumGridAlbum*)album fromTrack:(NSInteger)track {
    const size_t count = album->_tracks.get_count();
    if (count == 0) return;
    const size_t start = (track > 0 && (size_t)track < count) ? (size_t)track : 0;
    auto pm = playlist_manager::get();
    const size_t idx = [self playlistAtTop:pm];
    if (idx == SIZE_MAX) return;
    pm->playlist_clear(idx);
    pm->playlist_add_items(idx, album->_tracks, bit_array_false());
    pm->set_active_playlist(idx);
    pm->set_playing_playlist(idx);
    pm->playlist_set_focus_item(idx, start);
    pm->playlist_execute_default_action(idx, start);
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
