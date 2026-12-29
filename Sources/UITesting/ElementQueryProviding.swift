#if canImport(UIKit)
/// Element-type queries shared by ``LaunchedApp``, ``AppElement``, and ``AppQuery``,
/// mirroring `XCUIElementTypeQueryProvider`. Types not listed here are available
/// through `descendants(matching:)`.
@MainActor
public protocol ElementQueryProviding {

    /// All descendants of the given type.
    func descendants(matching type: ElementType) -> AppQuery
    /// Implementation hook: descendants of `type`, described as `.name` in failures.
    func _descendants(matching type: ElementType, named name: String) -> AppQuery
}

public extension ElementQueryProviding {

    var activityIndicators: AppQuery {
        _descendants(matching: .activityIndicator, named: "activityIndicators")
    }

    var alerts: AppQuery {
        _descendants(matching: .alert, named: "alerts")
    }

    var buttons: AppQuery {
        _descendants(matching: .button, named: "buttons")
    }

    var cells: AppQuery {
        _descendants(matching: .cell, named: "cells")
    }

    var collectionViews: AppQuery {
        _descendants(matching: .collectionView, named: "collectionViews")
    }

    var datePickers: AppQuery {
        _descendants(matching: .datePicker, named: "datePickers")
    }

    var icons: AppQuery {
        _descendants(matching: .icon, named: "icons")
    }

    var images: AppQuery {
        _descendants(matching: .image, named: "images")
    }

    var keyboards: AppQuery {
        _descendants(matching: .keyboard, named: "keyboards")
    }

    var keys: AppQuery {
        _descendants(matching: .key, named: "keys")
    }

    var links: AppQuery {
        _descendants(matching: .link, named: "links")
    }

    var maps: AppQuery {
        _descendants(matching: .map, named: "maps")
    }

    var menuItems: AppQuery {
        _descendants(matching: .menuItem, named: "menuItems")
    }

    var menus: AppQuery {
        _descendants(matching: .menu, named: "menus")
    }

    var navigationBars: AppQuery {
        _descendants(matching: .navigationBar, named: "navigationBars")
    }

    var otherElements: AppQuery {
        _descendants(matching: .other, named: "otherElements")
    }

    var pageIndicators: AppQuery {
        _descendants(matching: .pageIndicator, named: "pageIndicators")
    }

    var pickers: AppQuery {
        _descendants(matching: .picker, named: "pickers")
    }

    var pickerWheels: AppQuery {
        _descendants(matching: .pickerWheel, named: "pickerWheels")
    }

    var popovers: AppQuery {
        _descendants(matching: .popover, named: "popovers")
    }

    var progressIndicators: AppQuery {
        _descendants(matching: .progressIndicator, named: "progressIndicators")
    }

    var scrollViews: AppQuery {
        _descendants(matching: .scrollView, named: "scrollViews")
    }

    var searchFields: AppQuery {
        _descendants(matching: .searchField, named: "searchFields")
    }

    var secureTextFields: AppQuery {
        _descendants(matching: .secureTextField, named: "secureTextFields")
    }

    var segmentedControls: AppQuery {
        _descendants(matching: .segmentedControl, named: "segmentedControls")
    }

    var sheets: AppQuery {
        _descendants(matching: .sheet, named: "sheets")
    }

    var sliders: AppQuery {
        _descendants(matching: .slider, named: "sliders")
    }

    var staticTexts: AppQuery {
        _descendants(matching: .staticText, named: "staticTexts")
    }

    var statusBars: AppQuery {
        _descendants(matching: .statusBar, named: "statusBars")
    }

    var steppers: AppQuery {
        _descendants(matching: .stepper, named: "steppers")
    }

    var switches: AppQuery {
        _descendants(matching: .switch, named: "switches")
    }

    var tabBars: AppQuery {
        _descendants(matching: .tabBar, named: "tabBars")
    }

    var tables: AppQuery {
        _descendants(matching: .table, named: "tables")
    }

    var textFields: AppQuery {
        _descendants(matching: .textField, named: "textFields")
    }

    var textViews: AppQuery {
        _descendants(matching: .textView, named: "textViews")
    }

    var toggles: AppQuery {
        _descendants(matching: .toggle, named: "toggles")
    }

    var toolbars: AppQuery {
        _descendants(matching: .toolbar, named: "toolbars")
    }

    var webViews: AppQuery {
        _descendants(matching: .webView, named: "webViews")
    }

    var windows: AppQuery {
        _descendants(matching: .window, named: "windows")
    }

    func descendants(matching type: ElementType) -> AppQuery {
        _descendants(matching: type, named: "descendants(matching: .\(type.rawValue))")
    }
}
#endif
