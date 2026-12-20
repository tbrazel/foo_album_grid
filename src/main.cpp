#include "stdafx.h"

DECLARE_COMPONENT_VERSION(
    "Album Grid",
    "0.2.0",
    "Browse the Media Library as a grid of album covers.\n"
    "Add the \"album-grid\" element to your layout (View > Layout > Edit Layout).\n"
    "Click an album to see its tracks; double-click to play it."
);

VALIDATE_COMPONENT_FILENAME("foo_album_grid.dll");

FOOBAR2000_IMPLEMENT_CFG_VAR_DOWNGRADE;
