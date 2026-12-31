#!/bin/sh
# platform: host-agnostic
#   usage: objc-provider-manifest.sh header DECL OUT
#          objc-provider-manifest.sh manifest DECL ARCHIVE OUT ARCH ROLE SDK_SETTINGS COMPILER_RECEIPT SOURCE_RECEIPT
#          checks DECL against the providers Recaulk ships and against the encoding clang22 compiles for each
#          one's declaration, then writes the generated header or the provider manifest. Needs CC, TARGET_FLAGS, SDK and
#          LIPO in the environment (build/lib.sh recaulk_tools).
set -eu
die() { echo "objc-provider-manifest: $*" >&2; exit 1; }
[ "$#" -ge 3 ] || { sed -n 3,7p "$0" >&2; exit 2; }
mode=$1 decl=$2
: "${CC:?}" "${TARGET_FLAGS:?}" "${SDK?}"
# platform: an empty SDK is the system's own headers (the plain build on 10.9), so no -isysroot
probe_cc() {
  if [ -n "$SDK" ]; then "$CC" $TARGET_FLAGS -isysroot "$SDK" "$@"; else "$CC" $TARGET_FLAGS "$@"; fi
}

# spec: README.md "Objective-C methods" -- each provider Recaulk ships, one per line, tab-separated:
#       macro id class kind selector encoding implementation root frameworks(comma-separated)
providers() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    WORKSPACE recaulk.nsworkspace.open-urls.v1 NSWorkspace - \
    'openURLs:withApplicationAtURL:options:configuration:error:' '@56@0:8@16@24Q32@40^@48' \
    __recaulk_objc_workspace_open_urls __recaulk_objc_activate AppKit,Carbon \
    WORKSPACE_VOICEOVER recaulk.nsworkspace.is-voiceover-enabled.v1 NSWorkspace - isVoiceOverEnabled 'c16@0:8' \
    __recaulk_objc_workspace_is_voiceover_enabled __recaulk_objc_activate AppKit,Carbon \
    WORKSPACE_REDUCE_MOTION recaulk.nsworkspace.should-reduce-motion.v1 NSWorkspace - \
    accessibilityDisplayShouldReduceMotion 'c16@0:8' \
    __recaulk_objc_workspace_should_reduce_motion __recaulk_objc_activate AppKit,Carbon \
    TABLECOLUMN_TITLE recaulk.nstablecolumn.title.v1 NSTableColumn - title '@16@0:8' \
    __recaulk_objc_tablecolumn_title __recaulk_objc_activate AppKit,Carbon \
    TABLECOLUMN_SET_TITLE recaulk.nstablecolumn.set-title.v1 NSTableColumn - setTitle: \
    'v24@0:8@16' __recaulk_objc_tablecolumn_set_title __recaulk_objc_activate AppKit,Carbon \
    CONTROL_SINGLE_LINE recaulk.nscontrol.uses-single-line-mode.v1 NSControl - usesSingleLineMode 'c16@0:8' \
    __recaulk_objc_control_uses_single_line_mode __recaulk_objc_activate AppKit,Carbon \
    CONTROL_SET_SINGLE_LINE recaulk.nscontrol.set-uses-single-line-mode.v1 NSControl - setUsesSingleLineMode: \
    'v20@0:8c16' __recaulk_objc_control_set_uses_single_line_mode __recaulk_objc_activate AppKit,Carbon \
    CONTROL_LINE_BREAK recaulk.nscontrol.line-break-mode.v1 NSControl - lineBreakMode 'Q16@0:8' \
    __recaulk_objc_control_line_break_mode __recaulk_objc_activate AppKit,Carbon \
    CONTROL_SET_LINE_BREAK recaulk.nscontrol.set-line-break-mode.v1 NSControl - setLineBreakMode: 'v24@0:8Q16' \
    __recaulk_objc_control_set_line_break_mode __recaulk_objc_activate AppKit,Carbon \
    WINDOW_TITLEBAR_TRANSPARENT recaulk.nswindow.titlebar-appears-transparent.v1 NSWindow - titlebarAppearsTransparent \
    'c16@0:8' __recaulk_objc_window_titlebar_appears_transparent __recaulk_objc_activate AppKit,Carbon \
    WINDOW_SET_TITLEBAR_TRANSPARENT recaulk.nswindow.set-titlebar-appears-transparent.v1 NSWindow - \
    setTitlebarAppearsTransparent: 'v20@0:8c16' __recaulk_objc_window_set_titlebar_appears_transparent \
    __recaulk_objc_activate AppKit,Carbon \
    LOCALE_LANGUAGE_CODE recaulk.nslocale.language-code.v1 NSLocale - languageCode '@16@0:8' \
    __recaulk_objc_locale_language_code __recaulk_objc_activate_foundation Foundation \
    LOCALE_COUNTRY_CODE recaulk.nslocale.country-code.v1 NSLocale - countryCode '@16@0:8' \
    __recaulk_objc_locale_country_code __recaulk_objc_activate_foundation Foundation \
    STRING_CONTAINS recaulk.nsstring.contains-string.v1 NSString - containsString: 'c24@0:8@16' \
    __recaulk_objc_string_contains_string __recaulk_objc_activate_foundation Foundation \
    STRING_CONTAINS_CI recaulk.nsstring.localized-case-insensitive-contains-string.v1 NSString - \
    localizedCaseInsensitiveContainsString: 'c24@0:8@16' \
    __recaulk_objc_string_localized_case_insensitive_contains_string __recaulk_objc_activate_foundation Foundation
}
# spec: README.md "Objective-C methods" -- each schema-2 group's members, in providers()'s columns: a group is the run
#       of rows sharing its id, with one class, one root and one framework list. Each group has a root of its own,
#       since Drydock credits a group only from a root that adds nothing but its members.
groups() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    TIMER_SCHEDULED_BLOCK recaulk.nstimer.block-timers.v1 NSTimer + 'scheduledTimerWithTimeInterval:repeats:block:' \
    '@36@0:8d16c24@?28' __recaulk_objc_timer_scheduled_with_interval_block __recaulk_objc_activate_timer Foundation \
    TIMER_BLOCK recaulk.nstimer.block-timers.v1 NSTimer + 'timerWithTimeInterval:repeats:block:' \
    '@36@0:8d16c24@?28' __recaulk_objc_timer_with_interval_block __recaulk_objc_activate_timer Foundation \
    COLOR_LABEL recaulk.nscolor.label-colors.v1 NSColor + labelColor '@16@0:8' \
    __recaulk_objc_color_label __recaulk_objc_activate_color AppKit \
    COLOR_LINK recaulk.nscolor.label-colors.v1 NSColor + linkColor '@16@0:8' \
    __recaulk_objc_color_link __recaulk_objc_activate_color AppKit \
    VIEW_WILL_OPEN_MENU recaulk.nsview.menu-events.v1 NSView - willOpenMenu:withEvent: 'v32@0:8@16@24' \
    __recaulk_objc_view_will_open_menu __recaulk_objc_activate_view_menu AppKit \
    VIEW_DID_CLOSE_MENU recaulk.nsview.menu-events.v1 NSView - didCloseMenu:withEvent: 'v32@0:8@16@24' \
    __recaulk_objc_view_did_close_menu __recaulk_objc_activate_view_menu AppKit \
    VC_DID_LOAD recaulk.nsviewcontroller.lifecycle.v1 NSViewController - viewDidLoad 'v16@0:8' \
    __recaulk_objc_viewcontroller_did_load __recaulk_objc_activate_viewcontroller AppKit \
    VC_WILL_APPEAR recaulk.nsviewcontroller.lifecycle.v1 NSViewController - viewWillAppear 'v16@0:8' \
    __recaulk_objc_viewcontroller_will_appear __recaulk_objc_activate_viewcontroller AppKit \
    VC_DID_APPEAR recaulk.nsviewcontroller.lifecycle.v1 NSViewController - viewDidAppear 'v16@0:8' \
    __recaulk_objc_viewcontroller_did_appear __recaulk_objc_activate_viewcontroller AppKit \
    VC_WILL_DISAPPEAR recaulk.nsviewcontroller.lifecycle.v1 NSViewController - viewWillDisappear 'v16@0:8' \
    __recaulk_objc_viewcontroller_will_disappear __recaulk_objc_activate_viewcontroller AppKit \
    VC_DID_DISAPPEAR recaulk.nsviewcontroller.lifecycle.v1 NSViewController - viewDidDisappear 'v16@0:8' \
    __recaulk_objc_viewcontroller_did_disappear __recaulk_objc_activate_viewcontroller AppKit \
    VC_WILL_LAYOUT recaulk.nsviewcontroller.lifecycle.v1 NSViewController - viewWillLayout 'v16@0:8' \
    __recaulk_objc_viewcontroller_will_layout __recaulk_objc_activate_viewcontroller AppKit \
    VC_DID_LAYOUT recaulk.nsviewcontroller.lifecycle.v1 NSViewController - viewDidLayout 'v16@0:8' \
    __recaulk_objc_viewcontroller_did_layout __recaulk_objc_activate_viewcontroller AppKit \
    GRAPHICS_CONTEXT_CGCONTEXT recaulk.nsgraphicscontext.cgcontext.v1 NSGraphicsContext + \
    'graphicsContextWithCGContext:flipped:' '@28@0:8^{CGContext=}16c24' \
    __recaulk_objc_graphics_context_with_cgcontext __recaulk_objc_activate_graphics_context AppKit \
    GRAPHICS_PORT recaulk.nsgraphicscontext.graphics-port.v1 NSGraphicsContext - \
    CGContext '^{CGContext=}16@0:8' __recaulk_objc_graphics_port __recaulk_objc_activate_graphics_port AppKit \
    SCREEN_SAFE_AREA recaulk.nsscreen.safe-area.v1 NSScreen - \
    safeAreaInsets '{?=dddd}16@0:8' __recaulk_objc_screen_safe_area __recaulk_objc_activate_screen_safe_area AppKit \
    TEXT_FIELD_LABEL recaulk.nstextfield.factories.v1 NSTextField + \
    'labelWithString:' '@24@0:8@16' \
    __recaulk_objc_text_field_label __recaulk_objc_activate_text_field_factories AppKit \
    TEXT_FIELD_WRAPPING_LABEL recaulk.nstextfield.factories.v1 NSTextField + \
    'wrappingLabelWithString:' '@24@0:8@16' \
    __recaulk_objc_text_field_wrapping_label __recaulk_objc_activate_text_field_factories AppKit \
    TEXT_FIELD_ATTRIBUTED_LABEL recaulk.nstextfield.factories.v1 NSTextField + \
    'labelWithAttributedString:' '@24@0:8@16' \
    __recaulk_objc_text_field_attributed_label __recaulk_objc_activate_text_field_factories AppKit \
    TEXT_FIELD_EDITABLE recaulk.nstextfield.factories.v1 NSTextField + \
    'textFieldWithString:' '@24@0:8@16' \
    __recaulk_objc_text_field_editable __recaulk_objc_activate_text_field_factories AppKit \
    BUTTON_TITLE recaulk.nsbutton.factories.v1 NSButton + \
    'buttonWithTitle:target:action:' '@40@0:8@16@24:32' \
    __recaulk_objc_button_title __recaulk_objc_activate_button_factories AppKit \
    BUTTON_IMAGE recaulk.nsbutton.factories.v1 NSButton + \
    'buttonWithImage:target:action:' '@40@0:8@16@24:32' \
    __recaulk_objc_button_image __recaulk_objc_activate_button_factories AppKit \
    BUTTON_TITLE_IMAGE recaulk.nsbutton.factories.v1 NSButton + \
    'buttonWithTitle:image:target:action:' '@48@0:8@16@24@32:40' \
    __recaulk_objc_button_title_image __recaulk_objc_activate_button_factories AppKit \
    BUTTON_CHECKBOX recaulk.nsbutton.factories.v1 NSButton + \
    'checkboxWithTitle:target:action:' '@40@0:8@16@24:32' \
    __recaulk_objc_button_checkbox __recaulk_objc_activate_button_factories AppKit \
    BUTTON_RADIO recaulk.nsbutton.factories.v1 NSButton + \
    'radioButtonWithTitle:target:action:' '@40@0:8@16@24:32' \
    __recaulk_objc_button_radio __recaulk_objc_activate_button_factories AppKit \
    IMAGE_VIEW_IMAGE recaulk.nsimageview.factories.v1 NSImageView + \
    'imageViewWithImage:' '@24@0:8@16' \
    __recaulk_objc_image_view_image __recaulk_objc_activate_image_view_factories AppKit \
    VIEW_SET_AX_LABEL recaulk.nsview.accessibility.v1 NSView - setAccessibilityLabel: \
    'v24@0:8@16' __recaulk_objc_view_set_accessibility_label \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_AX_LABEL recaulk.nsview.accessibility.v1 NSView - accessibilityLabel \
    '@16@0:8' __recaulk_objc_view_accessibility_label \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_SET_AX_ROLE recaulk.nsview.accessibility.v1 NSView - setAccessibilityRole: \
    'v24@0:8@16' __recaulk_objc_view_set_accessibility_role \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_AX_ROLE recaulk.nsview.accessibility.v1 NSView - accessibilityRole \
    '@16@0:8' __recaulk_objc_view_accessibility_role \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_SET_AX_CHILDREN recaulk.nsview.accessibility.v1 NSView - setAccessibilityChildren: \
    'v24@0:8@16' __recaulk_objc_view_set_accessibility_children \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_AX_CHILDREN recaulk.nsview.accessibility.v1 NSView - accessibilityChildren \
    '@16@0:8' __recaulk_objc_view_accessibility_children \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_SET_AX_SELECTED_TEXT_RANGE recaulk.nsview.accessibility.v1 NSView - setAccessibilitySelectedTextRange: \
    'v32@0:8{_NSRange=QQ}16' __recaulk_objc_view_set_accessibility_selected_text_range \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_AX_SELECTED_TEXT_RANGE recaulk.nsview.accessibility.v1 NSView - accessibilitySelectedTextRange \
    '{_NSRange=QQ}16@0:8' __recaulk_objc_view_accessibility_selected_text_range \
    __recaulk_objc_activate_view_accessibility AppKit \
    VIEW_AX_FRAME recaulk.nsview.accessibility.v1 NSView - accessibilityFrame \
    '{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8' __recaulk_objc_view_accessibility_frame \
    __recaulk_objc_activate_view_accessibility AppKit \
    CELL_SET_AX_LABEL recaulk.nscell.accessibility.v1 NSCell - setAccessibilityLabel: \
    'v24@0:8@16' __recaulk_objc_cell_set_accessibility_label \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_AX_LABEL recaulk.nscell.accessibility.v1 NSCell - accessibilityLabel \
    '@16@0:8' __recaulk_objc_cell_accessibility_label \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_SET_AX_ROLE recaulk.nscell.accessibility.v1 NSCell - setAccessibilityRole: \
    'v24@0:8@16' __recaulk_objc_cell_set_accessibility_role \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_AX_ROLE recaulk.nscell.accessibility.v1 NSCell - accessibilityRole \
    '@16@0:8' __recaulk_objc_cell_accessibility_role \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_SET_AX_CHILDREN recaulk.nscell.accessibility.v1 NSCell - setAccessibilityChildren: \
    'v24@0:8@16' __recaulk_objc_cell_set_accessibility_children \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_AX_CHILDREN recaulk.nscell.accessibility.v1 NSCell - accessibilityChildren \
    '@16@0:8' __recaulk_objc_cell_accessibility_children \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_SET_AX_SELECTED_TEXT_RANGE recaulk.nscell.accessibility.v1 NSCell - setAccessibilitySelectedTextRange: \
    'v32@0:8{_NSRange=QQ}16' __recaulk_objc_cell_set_accessibility_selected_text_range \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_AX_SELECTED_TEXT_RANGE recaulk.nscell.accessibility.v1 NSCell - accessibilitySelectedTextRange \
    '{_NSRange=QQ}16@0:8' __recaulk_objc_cell_accessibility_selected_text_range \
    __recaulk_objc_activate_cell_accessibility AppKit \
    CELL_AX_FRAME recaulk.nscell.accessibility.v1 NSCell - accessibilityFrame \
    '{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8' __recaulk_objc_cell_accessibility_frame \
    __recaulk_objc_activate_cell_accessibility AppKit \
    STATUS_ITEM_BUTTON recaulk.nsstatusitem.button.v1 NSStatusItem - button '@16@0:8' \
    __recaulk_objc_status_item_button __recaulk_objc_activate_status_item AppKit \
    APPLICATION_ENUMERATE_WINDOWS recaulk.nsapplication.enumerate-windows.v1 NSApplication - \
    'enumerateWindowsWithOptions:usingBlock:' 'v32@0:8q16@?24' __recaulk_objc_application_enumerate_windows \
    __recaulk_objc_activate_application_windows AppKit \
    TOUCH_TYPE recaulk.nstouch.type.v1 NSTouch - type 'q16@0:8' __recaulk_objc_touch_type __recaulk_objc_activate_touch \
    AppKit \
    APPLICATION_EFFECTIVE_APPEARANCE recaulk.nsapplication.effective-appearance.v1 NSApplication - 'effectiveAppearance' '@16@0:8' \
    __recaulk_objc_application_effective_appearance __recaulk_objc_activate_appearance AppKit \
    WORKSPACE_REDUCE_TRANSPARENCY recaulk.nsworkspace.reduce-transparency.v1 NSWorkspace - 'accessibilityDisplayShouldReduceTransparency' 'c16@0:8' \
    __recaulk_objc_workspace_should_reduce_transparency __recaulk_objc_activate_reduce_transparency AppKit \
    WINDOW_TITLE_VISIBILITY recaulk.nswindow.title-visibility.v1 NSWindow - 'titleVisibility' 'q16@0:8' \
    __recaulk_objc_window_title_visibility __recaulk_objc_activate_window_title AppKit \
    WINDOW_SET_TITLE_VISIBILITY recaulk.nswindow.title-visibility.v1 NSWindow - 'setTitleVisibility:' 'v24@0:8q16' \
    __recaulk_objc_window_set_title_visibility __recaulk_objc_activate_window_title AppKit \
    WINDOW_TOOLBAR_STYLE recaulk.nswindow.toolbar-style.v1 NSWindow - 'toolbarStyle' 'q16@0:8' \
    __recaulk_objc_window_toolbar_style __recaulk_objc_activate_window_toolbar_style AppKit \
    WINDOW_SET_TOOLBAR_STYLE recaulk.nswindow.toolbar-style.v1 NSWindow - 'setToolbarStyle:' 'v24@0:8q16' \
    __recaulk_objc_window_set_toolbar_style __recaulk_objc_activate_window_toolbar_style AppKit \
    WINDOW_PERFORM_DRAG recaulk.nswindow.window-drag.v1 NSWindow - 'performWindowDragWithEvent:' 'v24@0:8@16' \
    __recaulk_objc_window_perform_drag __recaulk_objc_activate_window_drag AppKit \
    WINDOW_ALLOWS_TABBING recaulk.nswindow.automatic-tabbing.v1 NSWindow + 'allowsAutomaticWindowTabbing' 'c16@0:8' \
    __recaulk_objc_window_allows_automatic_tabbing __recaulk_objc_activate_window_tabbing AppKit \
    WINDOW_SET_ALLOWS_TABBING recaulk.nswindow.automatic-tabbing.v1 NSWindow + 'setAllowsAutomaticWindowTabbing:' 'v20@0:8c16' \
    __recaulk_objc_window_set_allows_automatic_tabbing __recaulk_objc_activate_window_tabbing AppKit \
    OPENGL_LAYER_COLORSPACE recaulk.caopengllayer.colorspace.v1 CAOpenGLLayer - 'colorspace' '^{CGColorSpace=}16@0:8' \
    __recaulk_objc_opengl_layer_colorspace __recaulk_objc_activate_opengl_layer QuartzCore \
    OPENGL_LAYER_SET_COLORSPACE recaulk.caopengllayer.colorspace.v1 CAOpenGLLayer - 'setColorspace:' 'v24@0:8^{CGColorSpace=}16' \
    __recaulk_objc_opengl_layer_set_colorspace __recaulk_objc_activate_opengl_layer QuartzCore \
    COLOR_SECONDARY_LABEL recaulk.nscolor.system-colors.v1 NSColor + 'secondaryLabelColor' '@16@0:8' \
    __recaulk_objc_color_secondary_label_color __recaulk_objc_activate_color_system AppKit \
    COLOR_TERTIARY_LABEL recaulk.nscolor.system-colors.v1 NSColor + 'tertiaryLabelColor' '@16@0:8' \
    __recaulk_objc_color_tertiary_label_color __recaulk_objc_activate_color_system AppKit \
    COLOR_QUATERNARY_LABEL recaulk.nscolor.system-colors.v1 NSColor + 'quaternaryLabelColor' '@16@0:8' \
    __recaulk_objc_color_quaternary_label_color __recaulk_objc_activate_color_system AppKit \
    COLOR_PLACEHOLDER_TEXT recaulk.nscolor.system-colors.v1 NSColor + 'placeholderTextColor' '@16@0:8' \
    __recaulk_objc_color_placeholder_text_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_BLUE recaulk.nscolor.system-colors.v1 NSColor + 'systemBlueColor' '@16@0:8' \
    __recaulk_objc_color_system_blue_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_BROWN recaulk.nscolor.system-colors.v1 NSColor + 'systemBrownColor' '@16@0:8' \
    __recaulk_objc_color_system_brown_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_GRAY recaulk.nscolor.system-colors.v1 NSColor + 'systemGrayColor' '@16@0:8' \
    __recaulk_objc_color_system_gray_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_GREEN recaulk.nscolor.system-colors.v1 NSColor + 'systemGreenColor' '@16@0:8' \
    __recaulk_objc_color_system_green_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_ORANGE recaulk.nscolor.system-colors.v1 NSColor + 'systemOrangeColor' '@16@0:8' \
    __recaulk_objc_color_system_orange_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_PINK recaulk.nscolor.system-colors.v1 NSColor + 'systemPinkColor' '@16@0:8' \
    __recaulk_objc_color_system_pink_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_PURPLE recaulk.nscolor.system-colors.v1 NSColor + 'systemPurpleColor' '@16@0:8' \
    __recaulk_objc_color_system_purple_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_RED recaulk.nscolor.system-colors.v1 NSColor + 'systemRedColor' '@16@0:8' \
    __recaulk_objc_color_system_red_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_YELLOW recaulk.nscolor.system-colors.v1 NSColor + 'systemYellowColor' '@16@0:8' \
    __recaulk_objc_color_system_yellow_color __recaulk_objc_activate_color_system AppKit \
    COLOR_SYSTEM_TEAL recaulk.nscolor.system-teal.v1 NSColor + 'systemTealColor' '@16@0:8' \
    __recaulk_objc_color_system_teal_color __recaulk_objc_activate_color_teal AppKit \
    COLOR_FIND_HIGHLIGHT recaulk.nscolor.find-highlight.v1 NSColor + 'findHighlightColor' '@16@0:8' \
    __recaulk_objc_color_find_highlight_color __recaulk_objc_activate_color_find AppKit \
    COLOR_UNEMPHASIZED_SELECTED_TEXT recaulk.nscolor.content-colors.v1 NSColor + 'unemphasizedSelectedTextColor' '@16@0:8' \
    __recaulk_objc_color_unemphasized_selected_text_color __recaulk_objc_activate_color_content AppKit \
    COLOR_UNEMPHASIZED_SELECTED_TEXT_BACKGROUND recaulk.nscolor.content-colors.v1 NSColor + 'unemphasizedSelectedTextBackgroundColor' '@16@0:8' \
    __recaulk_objc_color_unemphasized_selected_text_background_color __recaulk_objc_activate_color_content AppKit \
    COLOR_UNEMPHASIZED_SELECTED_CONTENT_BACKGROUND recaulk.nscolor.content-colors.v1 NSColor + 'unemphasizedSelectedContentBackgroundColor' '@16@0:8' \
    __recaulk_objc_color_unemphasized_selected_content_background_color __recaulk_objc_activate_color_content AppKit \
    COLOR_SELECTED_CONTENT_BACKGROUND recaulk.nscolor.content-colors.v1 NSColor + 'selectedContentBackgroundColor' '@16@0:8' \
    __recaulk_objc_color_selected_content_background_color __recaulk_objc_activate_color_content AppKit \
    COLOR_SEPARATOR recaulk.nscolor.content-colors.v1 NSColor + 'separatorColor' '@16@0:8' \
    __recaulk_objc_color_separator_color __recaulk_objc_activate_color_content AppKit \
    COLOR_ALTERNATING_CONTENT_BACKGROUNDS recaulk.nscolor.content-colors.v1 NSColor + 'alternatingContentBackgroundColors' '@16@0:8' \
    __recaulk_objc_color_alternating_content_background_colors __recaulk_objc_activate_color_content AppKit \
    COLOR_CONTROL_ACCENT recaulk.nscolor.content-colors.v1 NSColor + 'controlAccentColor' '@16@0:8' \
    __recaulk_objc_color_control_accent_color __recaulk_objc_activate_color_content AppKit \
    COLOR_SYSTEM_INDIGO recaulk.nscolor.system-indigo.v1 NSColor + 'systemIndigoColor' '@16@0:8' \
    __recaulk_objc_color_system_indigo_color __recaulk_objc_activate_color_indigo AppKit \
    COLOR_HSB recaulk.nscolor.hsb.v1 NSColor + 'colorWithColorSpace:hue:saturation:brightness:alpha:' '@56@0:8@16d24d32d40d48' \
    __recaulk_objc_color_hsb __recaulk_objc_activate_color_hsb AppKit \
    WORKSPACE_OPEN_APPLICATION recaulk.nsworkspace.open-configuration.v1 NSWorkspace - 'openApplicationAtURL:configuration:completionHandler:' 'v40@0:8@16@24@?32' \
    __recaulk_objc_workspace_open_application __recaulk_objc_activate_workspace_open AppKit \
    WORKSPACE_OPEN_URLS_WITH_APPLICATION recaulk.nsworkspace.open-configuration.v1 NSWorkspace - 'openURLs:withApplicationAtURL:configuration:completionHandler:' 'v48@0:8@16@24@32@?40' \
    __recaulk_objc_workspace_open_urls_with_application __recaulk_objc_activate_workspace_open AppKit \
    WORKSPACE_OPEN_URL recaulk.nsworkspace.open-configuration.v1 NSWorkspace - 'openURL:configuration:completionHandler:' 'v40@0:8@16@24@?32' \
    __recaulk_objc_workspace_open_url __recaulk_objc_activate_workspace_open AppKit
}
# spec: README.md "Objective-C methods" -- each adds-nothing group (Drydock objc-C, 2026-12-21): a root that registers no
#       method, declared so Drydock verifies its code and the source receipt closes its sends. One row each: id root
#       frameworks(comma-separated).
inert() {
  printf '%s\t%s\t%s\n' \
    recaulk.application-delegate.activation.v1 __recaulk_objc_activate_application_delegate AppKit
}
# spec: README.md "Objective-C methods" -- each own-absent group (a bridge an app calls on a class of its own), one
#       row per member: id root class_table frameworks selector encoding(10.9's) implementation declaration. Every
#       member super-sends its own selector, so each has a super_fallbacks record. The declaration is what its encoding
#       probe compiles.
bridges() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityAttributeNames '@16@0:8' __recaulk_objc_axb_attribute_names '- (NSArray *)accessibilityAttributeNames' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityAttributeValue: '@24@0:8@16' __recaulk_objc_axb_attribute_value \
    '- (id)accessibilityAttributeValue:(NSString *)attribute' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityIsAttributeSettable: 'c24@0:8@16' __recaulk_objc_axb_is_attribute_settable \
    '- (BOOL)accessibilityIsAttributeSettable:(NSString *)attribute' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilitySetValue:forAttribute: 'v32@0:8@16@24' __recaulk_objc_axb_set_value \
    '- (void)accessibilitySetValue:(id)value forAttribute:(NSString *)attribute' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityParameterizedAttributeNames '@16@0:8' __recaulk_objc_axb_parameterized_names \
    '- (NSArray *)accessibilityParameterizedAttributeNames' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityAttributeValue:forParameter: '@32@0:8@16@24' __recaulk_objc_axb_parameterized_value \
    '- (id)accessibilityAttributeValue:(NSString *)attribute forParameter:(id)parameter' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityActionNames '@16@0:8' __recaulk_objc_axb_action_names '- (NSArray *)accessibilityActionNames' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityActionDescription: '@24@0:8@16' __recaulk_objc_axb_action_description \
    '- (NSString *)accessibilityActionDescription:(NSString *)action' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityPerformAction: 'v24@0:8@16' __recaulk_objc_axb_perform_action \
    '- (void)accessibilityPerformAction:(NSString *)action' \
    recaulk.accessibility.bridge.v1 recaulk_accessibility_bridge __recaulk_objc_axb_bridged AppKit \
    accessibilityIsIgnored 'c16@0:8' __recaulk_objc_axb_is_ignored '- (BOOL)accessibilityIsIgnored'
}
# spec: README.md "Objective-C methods" -- each provider's method declared, compiled to measure clang22's encoding for
#       it: a legacy provider by its id, a group's member by ID:SELECTOR
probe_source() {
  case "$1" in
    recaulk.nstimer.block-timers.v1:scheduledTimerWithTimeInterval:repeats:block:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
+ (NSTimer *)scheduledTimerWithTimeInterval:(NSTimeInterval)interval repeats:(BOOL)repeats block:(void (^)(NSTimer *timer))block;
@end
@implementation RecaulkProviderEncoding
+ (NSTimer *)scheduledTimerWithTimeInterval:(NSTimeInterval)interval repeats:(BOOL)repeats block:(void (^)(NSTimer *timer))block { return nil; }
@end
EOF
    ;;
    recaulk.nstimer.block-timers.v1:timerWithTimeInterval:repeats:block:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
+ (NSTimer *)timerWithTimeInterval:(NSTimeInterval)interval repeats:(BOOL)repeats block:(void (^)(NSTimer *timer))block;
@end
@implementation RecaulkProviderEncoding
+ (NSTimer *)timerWithTimeInterval:(NSTimeInterval)interval repeats:(BOOL)repeats block:(void (^)(NSTimer *timer))block { return nil; }
@end
EOF
    ;;
    recaulk.nscolor.label-colors.v1:labelColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)labelColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)labelColor { return nil; }
@end
EOF
    ;;
    recaulk.nscolor.label-colors.v1:linkColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)linkColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)linkColor { return nil; }
@end
EOF
    ;;
    recaulk.nsview.menu-events.v1:willOpenMenu:withEvent:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSMenu, NSEvent;
@interface RecaulkProviderEncoding : NSObject
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event;
@end
@implementation RecaulkProviderEncoding
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event { (void)menu; (void)event; }
@end
EOF
    ;;
    recaulk.nsview.menu-events.v1:didCloseMenu:withEvent:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSMenu, NSEvent;
@interface RecaulkProviderEncoding : NSObject
- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event;
@end
@implementation RecaulkProviderEncoding
- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event { (void)menu; (void)event; }
@end
EOF
    ;;
    recaulk.nsviewcontroller.lifecycle.v1:viewDidLoad) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)viewDidLoad;
@end
@implementation RecaulkProviderEncoding
- (void)viewDidLoad {}
@end
EOF
    ;;
    recaulk.nsviewcontroller.lifecycle.v1:viewWillAppear) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)viewWillAppear;
@end
@implementation RecaulkProviderEncoding
- (void)viewWillAppear {}
@end
EOF
    ;;
    recaulk.nsviewcontroller.lifecycle.v1:viewDidAppear) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)viewDidAppear;
@end
@implementation RecaulkProviderEncoding
- (void)viewDidAppear {}
@end
EOF
    ;;
    recaulk.nsviewcontroller.lifecycle.v1:viewWillDisappear) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)viewWillDisappear;
@end
@implementation RecaulkProviderEncoding
- (void)viewWillDisappear {}
@end
EOF
    ;;
    recaulk.nsviewcontroller.lifecycle.v1:viewDidDisappear) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)viewDidDisappear;
@end
@implementation RecaulkProviderEncoding
- (void)viewDidDisappear {}
@end
EOF
    ;;
    recaulk.nsviewcontroller.lifecycle.v1:viewWillLayout) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)viewWillLayout;
@end
@implementation RecaulkProviderEncoding
- (void)viewWillLayout {}
@end
EOF
    ;;
    recaulk.nsviewcontroller.lifecycle.v1:viewDidLayout) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)viewDidLayout;
@end
@implementation RecaulkProviderEncoding
- (void)viewDidLayout {}
@end
EOF
    ;;
    recaulk.nsstatusitem.button.v1:button) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (id)button;
@end
@implementation RecaulkProviderEncoding
- (id)button { return nil; }
@end
EOF
    ;;
    recaulk.nsapplication.enumerate-windows.v1:enumerateWindowsWithOptions:usingBlock:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSWindow;
@interface RecaulkProviderEncoding : NSObject
- (void)enumerateWindowsWithOptions:(NSInteger)options usingBlock:(void (^)(NSWindow *window, BOOL *stop))block;
@end
@implementation RecaulkProviderEncoding
- (void)enumerateWindowsWithOptions:(NSInteger)options usingBlock:(void (^)(NSWindow *window, BOOL *stop))block {
    (void)options; (void)block;
}
@end
EOF
    ;;
    recaulk.nstouch.type.v1:type) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSInteger)type;
@end
@implementation RecaulkProviderEncoding
- (NSInteger)type { return 0; }
@end
EOF
    ;;
    recaulk.nsgraphicscontext.cgcontext.v1:graphicsContextWithCGContext:flipped:) cat <<'EOF'
#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>
@class NSGraphicsContext;
@interface RecaulkProviderEncoding : NSObject
+ (NSGraphicsContext *)graphicsContextWithCGContext:(CGContextRef)graphicsPort flipped:(BOOL)initialFlippedState;
@end
@implementation RecaulkProviderEncoding
+ (NSGraphicsContext *)graphicsContextWithCGContext:(CGContextRef)graphicsPort flipped:(BOOL)initialFlippedState { return nil; }
@end
EOF
    ;;
    recaulk.nsscreen.safe-area.v1:safeAreaInsets) cat <<'EOF'
#import <AppKit/AppKit.h>
@interface RecaulkProviderEncoding : NSObject
- (NSEdgeInsets)safeAreaInsets;
@end
@implementation RecaulkProviderEncoding
- (NSEdgeInsets)safeAreaInsets { return (NSEdgeInsets){0}; }
@end
EOF
    ;;
    recaulk.nsgraphicscontext.graphics-port.v1:CGContext) cat <<'EOF'
#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>
@interface RecaulkProviderEncoding : NSObject
- (CGContextRef)CGContext;
@end
@implementation RecaulkProviderEncoding
- (CGContextRef)CGContext { return NULL; }
@end
EOF
    ;;
    recaulk.nstextfield.factories.v1:labelWithString:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)labelWithString:(NSString *)s;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)labelWithString:(NSString *)s { return nil; }
@end
EOF
    ;;
    recaulk.nstextfield.factories.v1:wrappingLabelWithString:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)wrappingLabelWithString:(NSString *)s;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)wrappingLabelWithString:(NSString *)s { return nil; }
@end
EOF
    ;;
    recaulk.nstextfield.factories.v1:labelWithAttributedString:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)labelWithAttributedString:(NSAttributedString *)s;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)labelWithAttributedString:(NSAttributedString *)s { return nil; }
@end
EOF
    ;;
    recaulk.nstextfield.factories.v1:textFieldWithString:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)textFieldWithString:(NSString *)s;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)textFieldWithString:(NSString *)s { return nil; }
@end
EOF
    ;;
    recaulk.nsbutton.factories.v1:buttonWithTitle:target:action:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)buttonWithTitle:(NSString *)s target:(id)t action:(SEL)a;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)buttonWithTitle:(NSString *)s target:(id)t action:(SEL)a { return nil; }
@end
EOF
    ;;
    recaulk.nsbutton.factories.v1:buttonWithImage:target:action:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)buttonWithImage:(NSImage *)im target:(id)t action:(SEL)a;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)buttonWithImage:(NSImage *)im target:(id)t action:(SEL)a { return nil; }
@end
EOF
    ;;
    recaulk.nsbutton.factories.v1:buttonWithTitle:image:target:action:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)buttonWithTitle:(NSString *)s image:(NSImage *)im target:(id)t action:(SEL)a;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)buttonWithTitle:(NSString *)s image:(NSImage *)im target:(id)t action:(SEL)a { return nil; }
@end
EOF
    ;;
    recaulk.nsbutton.factories.v1:checkboxWithTitle:target:action:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)checkboxWithTitle:(NSString *)s target:(id)t action:(SEL)a;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)checkboxWithTitle:(NSString *)s target:(id)t action:(SEL)a { return nil; }
@end
EOF
    ;;
    recaulk.nsbutton.factories.v1:radioButtonWithTitle:target:action:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)radioButtonWithTitle:(NSString *)s target:(id)t action:(SEL)a;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)radioButtonWithTitle:(NSString *)s target:(id)t action:(SEL)a { return nil; }
@end
EOF
    ;;
    recaulk.nsimageview.factories.v1:imageViewWithImage:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSImage;
@interface RecaulkProviderEncoding : NSObject
+ (instancetype)imageViewWithImage:(NSImage *)im;
@end
@implementation RecaulkProviderEncoding
+ (instancetype)imageViewWithImage:(NSImage *)im { return nil; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:setAccessibilityLabel:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilityLabel:(NSString *)label;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilityLabel:(NSString *)label { (void)label; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:accessibilityLabel) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSString *)accessibilityLabel;
@end
@implementation RecaulkProviderEncoding
- (NSString *)accessibilityLabel { return nil; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:setAccessibilityRole:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilityRole:(NSString *)role;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilityRole:(NSString *)role { (void)role; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:accessibilityRole) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSString *)accessibilityRole;
@end
@implementation RecaulkProviderEncoding
- (NSString *)accessibilityRole { return nil; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:setAccessibilityChildren:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilityChildren:(NSArray *)children;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilityChildren:(NSArray *)children { (void)children; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:accessibilityChildren) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSArray *)accessibilityChildren;
@end
@implementation RecaulkProviderEncoding
- (NSArray *)accessibilityChildren { return nil; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:setAccessibilitySelectedTextRange:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilitySelectedTextRange:(NSRange)range;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilitySelectedTextRange:(NSRange)range { (void)range; }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:accessibilitySelectedTextRange) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSRange)accessibilitySelectedTextRange;
@end
@implementation RecaulkProviderEncoding
- (NSRange)accessibilitySelectedTextRange { return NSMakeRange(NSNotFound, 0); }
@end
EOF
    ;;
    recaulk.nsview.accessibility.v1:accessibilityFrame) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSRect)accessibilityFrame;
@end
@implementation RecaulkProviderEncoding
- (NSRect)accessibilityFrame { return NSZeroRect; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:setAccessibilityLabel:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilityLabel:(NSString *)label;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilityLabel:(NSString *)label { (void)label; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:accessibilityLabel) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSString *)accessibilityLabel;
@end
@implementation RecaulkProviderEncoding
- (NSString *)accessibilityLabel { return nil; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:setAccessibilityRole:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilityRole:(NSString *)role;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilityRole:(NSString *)role { (void)role; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:accessibilityRole) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSString *)accessibilityRole;
@end
@implementation RecaulkProviderEncoding
- (NSString *)accessibilityRole { return nil; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:setAccessibilityChildren:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilityChildren:(NSArray *)children;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilityChildren:(NSArray *)children { (void)children; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:accessibilityChildren) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSArray *)accessibilityChildren;
@end
@implementation RecaulkProviderEncoding
- (NSArray *)accessibilityChildren { return nil; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:setAccessibilitySelectedTextRange:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setAccessibilitySelectedTextRange:(NSRange)range;
@end
@implementation RecaulkProviderEncoding
- (void)setAccessibilitySelectedTextRange:(NSRange)range { (void)range; }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:accessibilitySelectedTextRange) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSRange)accessibilitySelectedTextRange;
@end
@implementation RecaulkProviderEncoding
- (NSRange)accessibilitySelectedTextRange { return NSMakeRange(NSNotFound, 0); }
@end
EOF
    ;;
    recaulk.nscell.accessibility.v1:accessibilityFrame) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSRect)accessibilityFrame;
@end
@implementation RecaulkProviderEncoding
- (NSRect)accessibilityFrame { return NSZeroRect; }
@end
EOF
    ;;
    recaulk.nsworkspace.open-urls.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSRunningApplication;
@interface RecaulkProviderEncoding : NSObject
- (NSRunningApplication *)openURLs:(NSArray *)u withApplicationAtURL:(NSURL *)a options:(NSUInteger)o configuration:(NSDictionary *)c error:(NSError **)e;
@end
@implementation RecaulkProviderEncoding
- (NSRunningApplication *)openURLs:(NSArray *)u withApplicationAtURL:(NSURL *)a options:(NSUInteger)o configuration:(NSDictionary *)c error:(NSError **)e { return nil; }
@end
EOF
    ;;
    recaulk.nsworkspace.is-voiceover-enabled.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (BOOL)isVoiceOverEnabled;
@end
@implementation RecaulkProviderEncoding
- (BOOL)isVoiceOverEnabled { return NO; }
@end
EOF
    ;;
    recaulk.nsworkspace.should-reduce-motion.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (BOOL)accessibilityDisplayShouldReduceMotion;
@end
@implementation RecaulkProviderEncoding
- (BOOL)accessibilityDisplayShouldReduceMotion { return NO; }
@end
EOF
    ;;
    recaulk.nslocale.language-code.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSString *)languageCode;
@end
@implementation RecaulkProviderEncoding
- (NSString *)languageCode { return nil; }
@end
EOF
    ;;
    recaulk.nslocale.country-code.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSString *)countryCode;
@end
@implementation RecaulkProviderEncoding
- (NSString *)countryCode { return nil; }
@end
EOF
    ;;
    recaulk.nsstring.contains-string.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (BOOL)containsString:(NSString *)str;
@end
@implementation RecaulkProviderEncoding
- (BOOL)containsString:(NSString *)str { return NO; }
@end
EOF
    ;;
    recaulk.nsstring.localized-case-insensitive-contains-string.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (BOOL)localizedCaseInsensitiveContainsString:(NSString *)str;
@end
@implementation RecaulkProviderEncoding
- (BOOL)localizedCaseInsensitiveContainsString:(NSString *)str { return NO; }
@end
EOF
    ;;
    recaulk.nscontrol.uses-single-line-mode.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (BOOL)usesSingleLineMode;
@end
@implementation RecaulkProviderEncoding
- (BOOL)usesSingleLineMode { return NO; }
@end
EOF
    ;;
    recaulk.nscontrol.set-uses-single-line-mode.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setUsesSingleLineMode:(BOOL)flag;
@end
@implementation RecaulkProviderEncoding
- (void)setUsesSingleLineMode:(BOOL)flag { (void)flag; }
@end
EOF
    ;;
    recaulk.nscontrol.line-break-mode.v1) cat <<'EOF'
#import <AppKit/AppKit.h>
@interface RecaulkProviderEncoding : NSObject
- (NSLineBreakMode)lineBreakMode;
@end
@implementation RecaulkProviderEncoding
- (NSLineBreakMode)lineBreakMode { return NSLineBreakByWordWrapping; }
@end
EOF
    ;;
    recaulk.nscontrol.set-line-break-mode.v1) cat <<'EOF'
#import <AppKit/AppKit.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setLineBreakMode:(NSLineBreakMode)mode;
@end
@implementation RecaulkProviderEncoding
- (void)setLineBreakMode:(NSLineBreakMode)mode { (void)mode; }
@end
EOF
    ;;
    recaulk.nswindow.titlebar-appears-transparent.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (BOOL)titlebarAppearsTransparent;
@end
@implementation RecaulkProviderEncoding
- (BOOL)titlebarAppearsTransparent { return NO; }
@end
EOF
    ;;
    recaulk.nswindow.set-titlebar-appears-transparent.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setTitlebarAppearsTransparent:(BOOL)flag;
@end
@implementation RecaulkProviderEncoding
- (void)setTitlebarAppearsTransparent:(BOOL)flag { (void)flag; }
@end
EOF
    ;;
    recaulk.nstablecolumn.title.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSString *)title;
@end
@implementation RecaulkProviderEncoding
- (NSString *)title { return nil; }
@end
EOF
    ;;
    recaulk.nstablecolumn.set-title.v1) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setTitle:(NSString *)title;
@end
@implementation RecaulkProviderEncoding
- (void)setTitle:(NSString *)title { (void)title; }
@end
EOF
    ;;
    recaulk.nsapplication.effective-appearance.v1:effectiveAppearance) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSAppearance;
@interface RecaulkProviderEncoding : NSObject
- (NSAppearance *)effectiveAppearance;
@end
@implementation RecaulkProviderEncoding
- (NSAppearance *)effectiveAppearance { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nsworkspace.reduce-transparency.v1:accessibilityDisplayShouldReduceTransparency) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (BOOL)accessibilityDisplayShouldReduceTransparency;
@end
@implementation RecaulkProviderEncoding
- (BOOL)accessibilityDisplayShouldReduceTransparency { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nswindow.title-visibility.v1:titleVisibility) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSInteger)titleVisibility;
@end
@implementation RecaulkProviderEncoding
- (NSInteger)titleVisibility { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nswindow.title-visibility.v1:setTitleVisibility:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setTitleVisibility:(NSInteger)visibility;
@end
@implementation RecaulkProviderEncoding
- (void)setTitleVisibility:(NSInteger)visibility { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nswindow.toolbar-style.v1:toolbarStyle) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (NSInteger)toolbarStyle;
@end
@implementation RecaulkProviderEncoding
- (NSInteger)toolbarStyle { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nswindow.toolbar-style.v1:setToolbarStyle:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setToolbarStyle:(NSInteger)style;
@end
@implementation RecaulkProviderEncoding
- (void)setToolbarStyle:(NSInteger)style { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nswindow.window-drag.v1:performWindowDragWithEvent:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSEvent;
@interface RecaulkProviderEncoding : NSObject
- (void)performWindowDragWithEvent:(NSEvent *)event;
@end
@implementation RecaulkProviderEncoding
- (void)performWindowDragWithEvent:(NSEvent *)event { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nswindow.automatic-tabbing.v1:allowsAutomaticWindowTabbing) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
+ (BOOL)allowsAutomaticWindowTabbing;
@end
@implementation RecaulkProviderEncoding
+ (BOOL)allowsAutomaticWindowTabbing { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nswindow.automatic-tabbing.v1:setAllowsAutomaticWindowTabbing:) cat <<'EOF'
#import <Foundation/Foundation.h>
@interface RecaulkProviderEncoding : NSObject
+ (void)setAllowsAutomaticWindowTabbing:(BOOL)allows;
@end
@implementation RecaulkProviderEncoding
+ (void)setAllowsAutomaticWindowTabbing:(BOOL)allows { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.caopengllayer.colorspace.v1:colorspace) cat <<'EOF'
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
@interface RecaulkProviderEncoding : NSObject
- (CGColorSpaceRef)colorspace;
@end
@implementation RecaulkProviderEncoding
- (CGColorSpaceRef)colorspace { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.caopengllayer.colorspace.v1:setColorspace:) cat <<'EOF'
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
@interface RecaulkProviderEncoding : NSObject
- (void)setColorspace:(CGColorSpaceRef)space;
@end
@implementation RecaulkProviderEncoding
- (void)setColorspace:(CGColorSpaceRef)space { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:secondaryLabelColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)secondaryLabelColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)secondaryLabelColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:tertiaryLabelColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)tertiaryLabelColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)tertiaryLabelColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:quaternaryLabelColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)quaternaryLabelColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)quaternaryLabelColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:placeholderTextColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)placeholderTextColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)placeholderTextColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemBlueColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemBlueColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemBlueColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemBrownColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemBrownColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemBrownColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemGrayColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemGrayColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemGrayColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemGreenColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemGreenColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemGreenColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemOrangeColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemOrangeColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemOrangeColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemPinkColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemPinkColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemPinkColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemPurpleColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemPurpleColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemPurpleColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemRedColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemRedColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemRedColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-colors.v1:systemYellowColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemYellowColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemYellowColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-teal.v1:systemTealColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemTealColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemTealColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.find-highlight.v1:findHighlightColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)findHighlightColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)findHighlightColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.content-colors.v1:unemphasizedSelectedTextColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)unemphasizedSelectedTextColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)unemphasizedSelectedTextColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.content-colors.v1:unemphasizedSelectedTextBackgroundColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)unemphasizedSelectedTextBackgroundColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)unemphasizedSelectedTextBackgroundColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.content-colors.v1:unemphasizedSelectedContentBackgroundColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)unemphasizedSelectedContentBackgroundColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)unemphasizedSelectedContentBackgroundColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.content-colors.v1:selectedContentBackgroundColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)selectedContentBackgroundColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)selectedContentBackgroundColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.content-colors.v1:separatorColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)separatorColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)separatorColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.content-colors.v1:alternatingContentBackgroundColors) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSArray *)alternatingContentBackgroundColors;
@end
@implementation RecaulkProviderEncoding
+ (NSArray *)alternatingContentBackgroundColors { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.content-colors.v1:controlAccentColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)controlAccentColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)controlAccentColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.system-indigo.v1:systemIndigoColor) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)systemIndigoColor;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)systemIndigoColor { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nscolor.hsb.v1:colorWithColorSpace:hue:saturation:brightness:alpha:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSColor, NSColorSpace;
@interface RecaulkProviderEncoding : NSObject
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)space hue:(CGFloat)h saturation:(CGFloat)s brightness:(CGFloat)v alpha:(CGFloat)a;
@end
@implementation RecaulkProviderEncoding
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)space hue:(CGFloat)h saturation:(CGFloat)s brightness:(CGFloat)v alpha:(CGFloat)a { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nsworkspace.open-configuration.v1:openApplicationAtURL:configuration:completionHandler:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSURL, NSArray, NSRunningApplication, NSError;
@interface RecaulkProviderEncoding : NSObject
- (void)openApplicationAtURL:(NSURL *)url configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
@end
@implementation RecaulkProviderEncoding
- (void)openApplicationAtURL:(NSURL *)url configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nsworkspace.open-configuration.v1:openURLs:withApplicationAtURL:configuration:completionHandler:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSURL, NSArray, NSRunningApplication, NSError;
@interface RecaulkProviderEncoding : NSObject
- (void)openURLs:(NSArray *)urls withApplicationAtURL:(NSURL *)application configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
@end
@implementation RecaulkProviderEncoding
- (void)openURLs:(NSArray *)urls withApplicationAtURL:(NSURL *)application configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler { __builtin_trap(); }
@end
EOF
    ;;
    recaulk.nsworkspace.open-configuration.v1:openURL:configuration:completionHandler:) cat <<'EOF'
#import <Foundation/Foundation.h>
@class NSURL, NSArray, NSRunningApplication, NSError;
@interface RecaulkProviderEncoding : NSObject
- (void)openURL:(NSURL *)url configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
@end
@implementation RecaulkProviderEncoding
- (void)openURL:(NSURL *)url configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler { __builtin_trap(); }
@end
EOF
    ;;
    *) die "InvalidDeclaration: no encoding probe for provider $1" ;;
  esac
}
legacy=$(providers | awk -F'\t' '
  { split($9, f, ","); fw = ""; for (i = 1; i in f; i++) fw = fw (i > 1 ? "," : "") "\"" f[i] "\""
    printf "%s{\"provider_id\":\"%s\",\"class\":\"%s\",\"method_kind\":\"%s\",\"selector\":\"%s\",\"encoding\":\"%s\",\"implementation_symbol\":\"%s\",\"activation_root\":\"%s\",\"required_frameworks\":[%s],\"framework_policy\":\"strong-linked-before-root\"}", (NR > 1 ? "," : ""), $2, $3, $4, $5, $6, $7, $8, fw }')
# spec: README.md "Objective-C methods" -- a group's rows agree on its class, root and frameworks, and are adjacent
grouped=$(groups | awk -F'\t' '
  $2 != id { if (seen[$2]++) { print "group " $2 " is not one run of rows" > "/dev/stderr"; exit 1 }
             split($9, f, ","); fw = ""; for (i = 1; i in f; i++) fw = fw (i > 1 ? "," : "") "\"" f[i] "\""
             if (NR > 1) printf "]},"
             printf "{\"provider_id\":\"%s\",\"class\":\"%s\",\"guard\":\"absent-only\",\"activation_root\":\"%s\",\"required_frameworks\":[%s],\"framework_policy\":\"strong-linked-before-root\",\"methods\":[", $2, $3, $8, fw
             id = $2; cls = $3; root = $8; fws = $9; n = 0 }
  $3 != cls || $8 != root || $9 != fws { print "group " $2 " mixes classes, roots or frameworks" > "/dev/stderr"; exit 1 }
  { printf "%s{\"kind\":\"%s\",\"selector\":\"%s\",\"encoding\":\"%s\",\"implementation_symbol\":\"%s\"}", (n++ ? "," : ""), $4, $5, $6, $7 }
  END { if (NR) printf "]}" }') || die "InvalidDeclaration: build/objc-provider-manifest.sh's groups are malformed"
# spec: README.md "Objective-C methods" -- a bridge's rows agree on its root, class table and frameworks, and are adjacent
bridged=$(bridges | awk -F'\t' '
  function close_group() { printf "],\"super_fallbacks\":[%s]}", fb }
  $1 != id { if (seen[$1]++) { print "bridge " $1 " is not one run of rows" > "/dev/stderr"; exit 1 }
             split($4, f, ","); fw = ""; for (i = 1; i in f; i++) fw = fw (i > 1 ? "," : "") "\"" f[i] "\""
             if (NR > 1) close_group()
             printf "%s{\"provider_id\":\"%s\",\"guard\":\"own-absent\",\"activation_root\":\"%s\",\"required_frameworks\":[%s],\"framework_policy\":\"strong-linked-before-root\",\"class_table\":\"%s\",\"methods\":[", (NR > 1 ? "," : ""), $1, $2, fw, $3
             id = $1; root = $2; table = $3; fws = $4; n = 0; fb = "" }
  $2 != root || $3 != table || $4 != fws { print "bridge " $1 " mixes roots, tables or frameworks" > "/dev/stderr"; exit 1 }
  { printf "%s{\"kind\":\"-\",\"selector\":\"%s\",\"encoding\":\"%s\",\"implementation_symbol\":\"%s\"}", (n ? "," : ""), $5, $6, $7
    fb = fb (n++ ? "," : "") "{\"implementation_symbol\":\"" $7 "\",\"selector\":\"" $5 "\"}" }
  END { if (NR) close_group() }') || die "InvalidDeclaration: build/objc-provider-manifest.sh's bridges are malformed"
inerted=$(inert | awk -F'\t' '
  seen[$1]++ { print "adds-nothing group " $1 " is listed twice" > "/dev/stderr"; exit 1 }
  { split($3, f, ","); fw = ""; for (i = 1; i in f; i++) fw = fw (i > 1 ? "," : "") "\"" f[i] "\""
    printf "%s{\"provider_id\":\"%s\",\"guard\":\"adds-nothing\",\"activation_root\":\"%s\",\"required_frameworks\":[%s],\"framework_policy\":\"strong-linked-before-root\",\"methods\":[]}", (NR > 1 ? "," : ""), $1, $2, fw }') \
  || die "InvalidDeclaration: build/objc-provider-manifest.sh's adds-nothing groups are malformed"
expected="{\"schema\":2,\"legacy_providers\":[$legacy],\"providers\":[$grouped${inerted:+,$inerted}${bridged:+,$bridged}]}"
[ -f "$decl" ] || die "InvalidDeclaration: $decl is missing"
[ "$(tr -d ' \t\r\n' < "$decl")" = "$expected" ] \
  || die "InvalidDeclaration: $decl is not the providers Recaulk ships (schema 2; build/objc-provider-manifest.sh lists them, each strong-linked-before-root)"

probe=$(mktemp -d "${TMPDIR:-/tmp}/objc-provider-manifest.XXXXXX")
trap 'rm -rf "$probe"' EXIT
providers > "$probe/providers.tsv"
groups > "$probe/groups.tsv"
n=0
while IFS='	' read -r macro id class kind selector encoding impl root frameworks; do
  n=$((n + 1)) key=$id
  probe_source "$key" > "$probe/$n.m"
  probe_cc -fno-objc-arc -fblocks -S -o "$probe/$n.s" "$probe/$n.m" \
    || die "CannotMeasure: clang22 could not compile the encoding probe for $key"
  compiled=$(awk '/^[ \t]*\.section[ \t]/ { m = ($0 ~ /__objc_methtype/) } m && /\.asciz/ { sub(/^[^"]*"/, ""); sub(/"[^"]*$/, ""); print }' "$probe/$n.s")
  [ "$compiled" = "$encoding" ] \
    || die "InvalidDeclaration: $key's declared encoding $encoding is not the compiled one, '$compiled'"
done < "$probe/providers.tsv"
while IFS='	' read -r macro id class kind selector encoding impl root frameworks; do
  n=$((n + 1))
  probe_source "$id:$selector" > "$probe/$n.m"
  probe_cc -fno-objc-arc -fblocks -S -o "$probe/$n.s" "$probe/$n.m" \
    || die "CannotMeasure: clang22 could not compile the encoding probe for $id:$selector"
  compiled=$(awk '/^[ \t]*\.section[ \t]/ { m = ($0 ~ /__objc_methtype/) } m && /\.asciz/ { sub(/^[^"]*"/, ""); sub(/"[^"]*$/, ""); print }' "$probe/$n.s")
  [ "$compiled" = "$encoding" ] \
    || die "InvalidDeclaration: $id:$selector's declared encoding $encoding is not the compiled one, '$compiled'"
done < "$probe/groups.tsv"
inert > "$probe/inert.tsv"
bridges > "$probe/bridges.tsv"
while IFS='	' read -r id root table frameworks selector encoding impl declaration; do
  n=$((n + 1))
  printf '#import <AppKit/AppKit.h>\n@interface RecaulkProviderEncoding : NSObject\n%s;\n@end\n@implementation RecaulkProviderEncoding\n%s { __builtin_trap(); }\n@end\n' \
    "$declaration" "$declaration" > "$probe/$n.m"
  probe_cc -fno-objc-arc -fblocks -S -o "$probe/$n.s" "$probe/$n.m" \
    || die "CannotMeasure: clang22 could not compile the encoding probe for $id:$selector"
  compiled=$(awk '/^[ \t]*\.section[ \t]/ { m = ($0 ~ /__objc_methtype/) } m && /\.asciz/ { sub(/^[^"]*"/, ""); sub(/"[^"]*$/, ""); print }' "$probe/$n.s")
  [ "$compiled" = "$encoding" ] \
    || die "InvalidDeclaration: $id:$selector's declared encoding $encoding is not the compiled one, '$compiled'"
done < "$probe/bridges.tsv"

sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
json_string() {
  awk 'BEGIN { ORS = "" }
       { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, "\\r")
         if (NR > 1) print "\\n"; print }
       END { if (NR > 0) print "\\n" }' "$1"
}

bridge_fallbacks() {
  awk -F'\t' -v id="$1" '$1 == id { printf "%s        {\n          \"implementation_symbol\" : \"%s\",\n          \"selector\" : \"%s\"\n        }", (n++ ? ",\n" : ""), $7, $5 } END { print "" }' "$probe/bridges.tsv"
}

case "$mode:$#" in
  header:3)
    {
      printf '/* Generated from checked declaration; compiled ABI verified. */\n'
      while IFS='	' read -r macro id class kind selector encoding impl root frameworks; do
        printf '#define RECAULK_%s_CLASS "%s"\n' "$macro" "$class"
        printf '#define RECAULK_%s_SELECTOR "%s"\n' "$macro" "$selector"
        printf '#define RECAULK_%s_ENCODING "%s"\n' "$macro" "$encoding"
      done < "$probe/providers.tsv"
      while IFS='	' read -r macro id class kind selector encoding impl root frameworks; do
        printf '#define RECAULK_%s_CLASS "%s"\n' "$macro" "$class"
        printf '#define RECAULK_%s_SELECTOR "%s"\n' "$macro" "$selector"
        printf '#define RECAULK_%s_ENCODING "%s"\n' "$macro" "$encoding"
      done < "$probe/groups.tsv"
    } > "$3.tmp" && mv "$3.tmp" "$3"
    ;;
  manifest:9)
    archive=$3 out=$4 arch=$5 role=$6 settings=$7 compiler=$8 sources=$9
    : "${LIPO:?}"
    case "$arch:$role" in x86_64:shipping|x86_64:native-test-only|arm64:native-test-only) ;;
      *) die "CannotMeasure: arch $arch and role $role are not a combination Recaulk builds" ;; esac
    # platform: 10.9's lipo has no -archs; its -info, like llvm-lipo's, ends with the architectures after the last ": "
    actual=$("$LIPO" -archs "$archive" 2>/dev/null) \
      || actual=$("$LIPO" -info "$archive" 2>/dev/null | sed -n 's/^.*: //p' | sed 's/ *$//')
    [ -n "$actual" ] || die "CannotMeasure: cannot read $archive's architectures"
    [ "$actual" = "$arch" ] || die "CannotMeasure: $archive is '$actual', not $arch"
    [ -s "$compiler" ] && [ -s "$sources" ] && [ -f "$settings" ] || die "CannotMeasure: build evidence missing"
    case "$arch" in arm64) minimum=11.0 ;; *) minimum=10.9 ;; esac
    {
      # spec: README.md "Objective-C methods" -- schema 2: legacy_providers first, as schema 1 listed them (a reader
      #       taking the first implementation_symbol still finds openURLs), then the groups
      printf '{\n  "schema" : 2,\n  "legacy_providers" : [\n'
      n=0
      while IFS='	' read -r macro id class kind selector encoding impl root frameworks; do
        [ "$n" = 0 ] || printf '    },\n'
        n=$((n + 1))
        printf '    {\n      "provider_id" : "%s",\n' "$id"
        printf '      "class" : "%s",\n      "method_kind" : "%s",\n' "$class" "$kind"
        printf '      "selector" : "%s",\n      "encoding" : "%s",\n' "$selector" "$encoding"
        printf '      "implementation_symbol" : "%s",\n' "$impl"
        printf '      "activation_root" : "%s",\n' "$root"
        printf '      "required_frameworks" : [\n'
        printf '%s\n' "$frameworks" | tr ',' '\n' | awk '{ printf "%s        \"%s\"", (NR > 1 ? ",\n" : ""), $0 } END { print "" }'
        printf '      ],\n'
        printf '      "framework_policy" : "strong-linked-before-root"\n'
      done < "$probe/providers.tsv"
      printf '    }\n  ],\n  "providers" : [\n'
      gid=
      while IFS='	' read -r macro id class kind selector encoding impl root frameworks; do
        if [ "$id" != "$gid" ]; then
          [ -z "$gid" ] || printf '\n      ]\n    },\n'
          gid=$id
          printf '    {\n      "provider_id" : "%s",\n' "$id"
          printf '      "class" : "%s",\n      "guard" : "absent-only",\n' "$class"
          printf '      "activation_root" : "%s",\n' "$root"
          printf '      "required_frameworks" : [\n'
          printf '%s\n' "$frameworks" | tr ',' '\n' | awk '{ printf "%s        \"%s\"", (NR > 1 ? ",\n" : ""), $0 } END { print "" }'
          printf '      ],\n'
          printf '      "framework_policy" : "strong-linked-before-root",\n'
          printf '      "methods" : [\n'
        else
          printf ',\n'
        fi
        printf '        {\n          "kind" : "%s",\n          "selector" : "%s",\n' "$kind" "$selector"
        printf '          "encoding" : "%s",\n          "implementation_symbol" : "%s"\n        }' "$encoding" "$impl"
      done < "$probe/groups.tsv"
      [ -z "$gid" ] || printf '\n      ]\n    }'
      iid=
      while IFS='	' read -r id root frameworks; do
        [ -z "$gid$iid" ] || printf ',\n'
        iid=$id
        printf '    {\n      "provider_id" : "%s",\n      "guard" : "adds-nothing",\n' "$id"
        printf '      "activation_root" : "%s",\n' "$root"
        printf '      "required_frameworks" : [\n'
        printf '%s\n' "$frameworks" | tr ',' '\n' | awk '{ printf "%s        \"%s\"", (NR > 1 ? ",\n" : ""), $0 } END { print "" }'
        printf '      ],\n'
        printf '      "framework_policy" : "strong-linked-before-root",\n'
        printf '      "methods" : []\n    }'
      done < "$probe/inert.tsv"
      gid=$gid$iid
      bid=
      while IFS='	' read -r id root table frameworks selector encoding impl declaration; do
        if [ "$id" != "$bid" ]; then
          [ -z "$bid" ] || { printf '\n      ],\n      "super_fallbacks" : [\n'; bridge_fallbacks "$bid"; printf '      ]\n    }'; }
          [ -z "$gid$bid" ] || printf ',\n'
          bid=$id
          printf '    {\n      "provider_id" : "%s",\n      "guard" : "own-absent",\n' "$id"
          printf '      "activation_root" : "%s",\n' "$root"
          printf '      "required_frameworks" : [\n'
          printf '%s\n' "$frameworks" | tr ',' '\n' | awk '{ printf "%s        \"%s\"", (NR > 1 ? ",\n" : ""), $0 } END { print "" }'
          printf '      ],\n'
          printf '      "framework_policy" : "strong-linked-before-root",\n'
          printf '      "class_table" : "%s",\n' "$table"
          printf '      "methods" : [\n'
        else
          printf ',\n'
        fi
        printf '        {\n          "kind" : "-",\n          "selector" : "%s",\n' "$selector"
        printf '          "encoding" : "%s",\n          "implementation_symbol" : "%s"\n        }' "$encoding" "$impl"
      done < "$probe/bridges.tsv"
      [ -z "$bid" ] || { printf '\n      ],\n      "super_fallbacks" : [\n'; bridge_fallbacks "$bid"; printf '      ]\n    }'; }
      [ -z "$gid$bid" ] || printf '\n'
      printf '  ],\n'
      printf '  "build" : {\n'
      printf '    "archive_path" : "lib/librecaulk-objc.a",\n'
      printf '    "archive_sha256" : "%s",\n' "$(sha256 "$archive")"
      printf '    "architecture" : "%s",\n' "$actual"
      printf '    "artifact_role" : "%s",\n' "$role"
      printf '    "minimum_macos" : "%s",\n' "$minimum"
      printf '    "sdk_settings_sha256" : "%s",\n' "$(sha256 "$settings")"
      printf '    "compiler_identity" : "%s",\n' "$(json_string "$compiler")"
      printf '    "source_inputs_receipt" : "%s",\n' "$(json_string "$sources")"
      printf '    "source_inputs_sha256" : "%s"\n' "$(sha256 "$sources")"
      printf '  }\n}\n'
    } > "$out.tmp" && mv "$out.tmp" "$out"
    ;;
  *) sed -n 3,7p "$0" >&2; exit 2 ;;
esac
