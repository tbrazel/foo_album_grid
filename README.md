# foo_album_grid

An album-art grid for **foobar2000 for Mac**, like the Albums view in Apple Music.
It shows every album in your Media Library as a cover tile with its title and artist.

- Tiles resize to fill the row as the panel gets wider or narrower.
- Type in the search field to filter by album, artist or year.
- Click a tile to open its track list in a panel under that row, like iTunes. Click it
  again, press Esc, or use the close button to hide it. Space opens or closes the
  selected album.
- Double-click a track in the panel to play the album from that track.
- Double-click a tile, or select it and press Return, to play that album.
- Right-click a tile for **Play**, **Add to Current Playlist** and **Send to New Playlist**.
- The grid updates when your Media Library changes.

Requires foobar2000 for Mac v2.x on macOS 12 or newer, Apple Silicon.

## Build and install

You need Xcode installed and selected (`xcode-select -p` should point inside `Xcode.app`).

```sh
cd ~/Documents/GitHub/foobar2000/components/foo_album_grid
./build.sh install
```

The first build downloads the foobar2000 SDK into
`~/Documents/GitHub/foobar2000/foobar2000-SDK` and builds its libraries. Later builds
reuse it, and other components in `components/` can share it.

`install` copies `foo_album_grid.component` into
`~/Library/foobar2000-v2/user-components`. Restart foobar2000 afterwards.
The build also produces a `.fb2k-component` file in `build/` that can be installed
from foobar2000's Components preferences page.

## Add it to your layout

Go to **View > Layout > Edit Layout…** and add an `album-grid` element. For example,
to put it in a tab next to the playlist:

```text
splitter horizontal style=thin
 playback-controls
 tabs
  album-grid tab-name="Albums"
  playlist tab-name="Playlist"
```

Or side by side with the playlist:

```text
splitter horizontal style=thin
 playback-controls
 splitter vertical style=thin
  album-grid
  playlist
```

### Options

Write these after `album-grid` in the layout, for example `album-grid size=200`.

| Option | Default | What it does |
| --- | --- | --- |
| `size` | `160` | Smallest tile width, in points (80–400). |
| `playlist` | `"Album Grid"` | Playlist that gets replaced when you play an album. The grid keeps it at the top of the playlist list. |
| `sort` | `"%album artist%\|%date%\|%album%\|%discnumber%\|%tracknumber%\|%path_sort%"` | Order of albums, and of tracks within an album. |
| `group` | `"$lower(%album artist%)\|$lower($if2(%album%,$directory(%path%)))"` | Which tracks count as one album. |

`sort` and `group` use foobar2000 title formatting. To order albums by title instead
of by artist, use `sort="%album%|%discnumber%|%tracknumber%"`.

## How it works

The component registers a Mac UI element (`ui_element_mac`) that returns an
`NSViewController` with an `NSCollectionView`. It reads tracks from `library_manager`,
groups them by title formatting, and loads front covers in the background through
foobar2000's album art manager, so it uses the same embedded and folder art as the
rest of foobar2000. Covers are downscaled with ImageIO and cached in memory.
