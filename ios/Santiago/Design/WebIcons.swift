// Written by scripts/build-web-look.mjs from the web app: change it there and run the script.
import SwiftUI

extension WebIcon {
    /// src/app/sheet.ts KICON: journeys, places, everything in a sheet
    enum K {
        static let more = WebIcon(width: 2, [.line("M5 12L5.01 12M12 12L12.01 12M19 12L19.01 12", width: 4)])
        static let back = WebIcon(width: 2, [.line("M19 12L5 12M11 6L5 12L11 18")], isAlong: true)
        static let close = WebIcon(width: 2, [.line("M6 6L18 18M18 6L6 18")])
        static let nav = WebIcon(width: 2, [.both("M12 3L19 20L12 16L5 20Z")])
        static let clock = WebIcon(width: 2, [.line("M3.5 12C3.5 16.694 7.306 20.5 12 20.5C16.694 20.5 20.5 16.694 20.5 12C20.5 7.306 16.694 3.5 12 3.5C7.306 3.5 3.5 7.306 3.5 12Z"), .line("M12 7.5L12 12L15 14")])
        static let walk = WebIcon(width: 2, [.both("M11.3 4.5C11.3 5.439 12.061 6.2 13 6.2C13.939 6.2 14.7 5.439 14.7 4.5C14.7 3.561 13.939 2.8 13 2.8C12.061 2.8 11.3 3.561 11.3 4.5Z"), .line("M9.5 21L11.7 14.8L9.3 12.2L10.6 8L13.6 11L16.6 11.8M10.6 8L7.8 9.4L7 12.6M11.7 14.8L14.9 17.2L15.8 21")])
        static let tram = WebIcon(width: 2, [.line("M9 5.5L15 5.5C16.657 5.5 18 6.843 18 8.5L18 14C18 15.657 16.657 17 15 17L9 17C7.343 17 6 15.657 6 14L6 8.5C6 6.843 7.343 5.5 9 5.5Z"), .line("M6 11.5L18 11.5M9.5 20.5L10.5 17M14.5 20.5L13.5 17M12 5.5L12 3M9 3L15 3"), .line("M9.5 14.2L9.51 14.2M14.5 14.2L14.51 14.2", width: 2.6)])
        static let bus = WebIcon(width: 2, [.line("M8 4L16 4C17.657 4 19 5.343 19 7L19 14C19 15.657 17.657 17 16 17L8 17C6.343 17 5 15.657 5 14L5 7C5 5.343 6.343 4 8 4Z"), .line("M5 11L19 11M8 17L8 19.5M16 17L16 19.5"), .line("M8.6 14L8.61 14M15.4 14L15.41 14", width: 2.6)])
        static let rail = WebIcon(width: 2, [.line("M9.5 3L14.5 3C16.433 3 18 4.567 18 6.5L18 13.5C18 15.433 16.433 17 14.5 17L9.5 17C7.567 17 6 15.433 6 13.5L6 6.5C6 4.567 7.567 3 9.5 3Z"), .line("M6 10.5L18 10.5M9 21L11 17M15 21L13 17"), .line("M9.5 13.8L9.51 13.8M14.5 13.8L14.51 13.8", width: 2.6)])
        static let boat = WebIcon(width: 2, [.line("M3 18.5C4.5 19.9 6 19.9 7.5 18.5C9 17.1 10.5 17.1 12 18.5C13.5 19.9 15 19.9 16.5 18.5C18 17.1 19.5 17.1 21 18.5M5.2 15L4.2 11L19.8 11L18.8 15M8 11L8 6.5L16 6.5L16 11M12 6.5L12 4")])
        static let cable = WebIcon(width: 2, [.line("M3 5.5L21 3M12 4.3L12 8"), .line("M9.5 8L14.5 8C15.881 8 17 9.119 17 10.5L17 16C17 17.381 15.881 18.5 14.5 18.5L9.5 18.5C8.119 18.5 7 17.381 7 16L7 10.5C7 9.119 8.119 8 9.5 8Z"), .line("M7 13L17 13")])
        static let stairsUp = WebIcon(width: 2, [.line("M4 20L8 20L8 16L12 16L12 12L16 12L16 8L20 8M5 10L10 5M10 5L6.5 5M10 5L10 8.5")])
        static let stairsDown = WebIcon(width: 2, [.line("M4 20L8 20L8 16L12 16L12 12L16 12L16 8L20 8M5 4L10 9M10 9L6.5 9M10 9L10 5.5")])
        static let flag = WebIcon(width: 2, [.line("M5 21L5 4M5 4.5L17 4.5L14.5 8.5L17 12.5L5 12.5")])
        static let dot = WebIcon(width: 2, [.both("M8 12C8 14.209 9.791 16 12 16C14.209 16 16 14.209 16 12C16 9.791 14.209 8 12 8C9.791 8 8 9.791 8 12Z")])
        static let right = WebIcon(width: 2, [.line("M9 5L16 12L9 19")], isAlong: true)
        static let down = WebIcon(width: 2, [.line("M5 9L12 16L19 9")])
        static let up = WebIcon(width: 2, [.line("M5 15L12 8L19 15")])
        static let stay = WebIcon(width: 2, [.line("M12 4.5L12 19.5M6 13.5L12 19.5L18 13.5")])
        static let go = WebIcon(width: 2, [.line("M5 12L19 12M13 6L19 12L13 18")], isAlong: true)
        static let check = WebIcon(width: 2, [.line("M5 12.5L9.5 17L19 7")])
        static let bookmark = WebIcon(width: 2, [.line("M7 4L17 4L17 20L12 16.2L7 20Z")])
        static let share = WebIcon(width: 2, [.line("M12 15L12 3.5M12 3.5L8 7.5M12 3.5L16 7.5M5 12.5L5 20L19 20L19 12.5")])
        static let map = WebIcon(width: 2, [.line("M9 4L3 6.2L3 20L9 17.8L15 20L21 17.8L21 4L15 6.2L9 4ZM9 4L9 17.8M15 6.2L15 20")])
        static let refresh = WebIcon(width: 2, [.line("M19.5 12C19.5 15.551 17.008 18.616 13.532 19.341C10.055 20.066 6.546 18.254 5.126 14.999C3.706 11.744 4.763 7.939 7.659 5.883C10.555 3.827 14.496 4.085 17.1 6.5M19.5 4.5L19.5 8.5L15.5 8.5")])
        static let list = WebIcon(width: 2, [.line("M9 6.5L20 6.5M9 12L20 12M9 17.5L20 17.5"), .line("M4.5 6.5L4.51 6.5M4.5 12L4.51 12M4.5 17.5L4.51 17.5", width: 2.8)])
        static let alert = WebIcon(width: 2, [.line("M12 4L21.3 20L2.7 20L12 4ZM12 10L12 14.5"), .line("M12 17.3L12.01 17.3", width: 2.6)])
        static let info = WebIcon(width: 2, [.line("M3.5 12C3.5 16.694 7.306 20.5 12 20.5C16.694 20.5 20.5 16.694 20.5 12C20.5 7.306 16.694 3.5 12 3.5C7.306 3.5 3.5 7.306 3.5 12Z"), .line("M12 11L12 16.5"), .line("M12 7.7L12.01 7.7", width: 2.6)])
        static let ticket = WebIcon(width: 2, [.line("M4 7L20 7L20 10C18.895 10 18 10.895 18 12C18 13.105 18.895 14 20 14L20 17L4 17L4 14C5.105 14 6 13.105 6 12C6 10.895 5.105 10 4 10Z"), .line("M15 7.5L15 9M15 11.25L15 12.75M15 15L15 16.5")])
        static let arrow = WebIcon(width: 2, [.both("M12 3.5L17.5 18.5L12 15.2L6.5 18.5Z")])
        static let cube = WebIcon(width: 2, [.line("M12 3L20 7.5L20 16.5L12 21L4 16.5L4 7.5ZM4 7.5L12 12L20 7.5M12 12L12 21")])
        static let temp = WebIcon(width: 2, [.line("M10 13.8L10 5.5C10 4.395 10.895 3.5 12 3.5C13.105 3.5 14 4.395 14 5.5L14 13.8C15.568 14.705 16.332 16.551 15.864 18.299C15.395 20.048 13.81 21.264 12 21.264C10.19 21.264 8.605 20.048 8.136 18.299C7.668 16.551 8.432 14.705 10 13.8Z"), .line("M12 16.5L12 9")])
        static let shelter = WebIcon(width: 2, [.line("M3 10.5L12 4L21 10.5M6 9L6 20L18 20L18 9")])
        static let join = WebIcon(width: 2, [.line("M6 4L6 7C6 12 12 11 12 16L12 20M18 4L18 7C18 12 12 11 12 16")])
        static let bell = WebIcon(width: 2, [.line("M6 16.5L6 11C6 7.686 8.686 5 12 5C15.314 5 18 7.686 18 11L18 16.5L19.5 18.5L4.5 18.5Z"), .line("M10 20.5C10 21.605 10.895 22.5 12 22.5C13.105 22.5 14 21.605 14 20.5")])
    }

    /// src/app/search.ts KIND: what a result is, with the colour of its disc
    enum Kind {
        static let address = WebIcon(width: 2.2, [.line("M12 21C12 21 5.5 15 5.5 10C5.5 6.41 8.41 3.5 12 3.5C15.59 3.5 18.5 6.41 18.5 10C18.5 15 12 21 12 21Z"), .line("M9.7 10C9.7 11.27 10.73 12.3 12 12.3C13.27 12.3 14.3 11.27 14.3 10C14.3 8.73 13.27 7.7 12 7.7C10.73 7.7 9.7 8.73 9.7 10Z")], tile: Palette.tang)
        static let other = WebIcon(width: 2.2, [.line("M12 21C12 21 5.5 15 5.5 10C5.5 6.41 8.41 3.5 12 3.5C15.59 3.5 18.5 6.41 18.5 10C18.5 15 12 21 12 21Z"), .line("M9.7 10C9.7 11.27 10.73 12.3 12 12.3C13.27 12.3 14.3 11.27 14.3 10C14.3 8.73 13.27 7.7 12 7.7C10.73 7.7 9.7 8.73 9.7 10Z")], tile: Palette.navy)
        static let postcode = WebIcon(width: 2.2, [.line("M4 6L20 6L20 18L4 18ZM4 7L12 13L20 7")], tile: Palette.navy)
        static let bar = WebIcon(width: 2.2, [.line("M5 4L19 4L12 12ZM12 12L12 20M8 20L16 20")], tile: Palette.rose)
        static let mountain = WebIcon(width: 2.2, [.line("M2.5 19.5L9 7.5L13 14.5L15.5 11L21.5 19.5Z")], tile: Palette.rose)
        static let drink = WebIcon(width: 2.2, [.line("M12 3C12 3 18 9.5 18 14C18 17.314 15.314 20 12 20C8.686 20 6 17.314 6 14C6 9.5 12 3 12 3Z")], tile: Palette.navy)
        static let health = WebIcon(width: 2.2, [.line("M9.5 4L14.5 4L14.5 9.5L20 9.5L20 14.5L14.5 14.5L14.5 20L9.5 20L9.5 14.5L4 14.5L4 9.5L9.5 9.5Z")], tile: Palette.rose)
        static let sport = WebIcon(width: 2.2, [.line("M6.5 7L6.5 17M17.5 7L17.5 17M3.5 10L3.5 14M20.5 10L20.5 14M6.5 12L17.5 12")], tile: Palette.navy)
        static let shop = WebIcon(width: 2.2, [.line("M5 8L19 8L18 21L6 21ZM9 8L9 6C9 4.343 10.343 3 12 3C13.657 3 15 4.343 15 6L15 8")], tile: Palette.sun, ink: Color(hex: 0x344D77))
        static let nature = WebIcon(width: 2.2, [.line("M12 3L18 11.5L14.5 11.5L19 17L5 17L9.5 11.5L6 11.5ZM12 17L12 21")], tile: Palette.sun, ink: Color(hex: 0x344D77))
        static let city = WebIcon(width: 2.2, [.line("M3 21L21 21M5 21L5 11L10 8L10 21M10 21L10 5L19 9L19 21M14 10L16 10M14 14L16 14M14 18L16 18")], tile: Palette.navy)
        static let water = WebIcon(width: 2.2, [.line("M3 9.5C5 7.5 7 7.5 9 9.5C11 11.5 13 11.5 15 9.5C17 7.5 19 7.5 21 9.5M3 15.5C5 13.5 7 13.5 9 15.5C11 17.5 13 17.5 15 15.5C17 13.5 19 13.5 21 15.5")], tile: Palette.navy)
        static let building = WebIcon(width: 2.2, [.line("M5 21L5 4L19 4L19 21M3 21L21 21M9 8L11 8M13 8L15 8M9 12L11 12M13 12L15 12M10 21L10 17L14 17L14 21")], tile: Palette.rose)
        static let station = WebIcon(width: 2.2, [.line("M7 3L17 3C18.657 3 20 4.343 20 6L20 14C20 15.657 18.657 17 17 17L7 17C5.343 17 4 15.657 4 14L4 6C4 4.343 5.343 3 7 3ZM4 10L20 10M8 17L6 21M16 17L18 21")], tile: Palette.navy)
        static let food = WebIcon(width: 2.2, [.line("M7 3L7 10C7 11.105 7.895 12 9 12L9 21M11 3L11 10C11 11.105 10.105 12 9 12M9 3L9 8M17 21L17 3C15 4 14 7 14 11L17 11")], tile: Palette.tang)
        static let cafe = WebIcon(width: 2.2, [.line("M5 9L16 9L16 14C16 16.761 13.761 19 11 19L10 19C7.239 19 5 16.761 5 14ZM16 10L17.5 10C18.881 10 20 11.119 20 12.5C20 13.881 18.881 15 17.5 15L16 15M8 3C8 4.5 9 4.5 9 6M12 3C12 4.5 13 4.5 13 6")], tile: Palette.tang)
        static let money = WebIcon(width: 2.2, [.line("M5 6L19 6C20.105 6 21 6.895 21 8L21 16C21 17.105 20.105 18 19 18L5 18C3.895 18 3 17.105 3 16L3 8C3 6.895 3.895 6 5 6Z"), .line("M9.5 12C9.5 13.381 10.619 14.5 12 14.5C13.381 14.5 14.5 13.381 14.5 12C14.5 10.619 13.381 9.5 12 9.5C10.619 9.5 9.5 10.619 9.5 12Z"), .line("M6.5 9.5L6.5 14.5M17.5 9.5L17.5 14.5")], tile: Palette.navy)
        static let toilet = WebIcon(width: 2.2, [.line("M5.9 5C5.9 5.884 6.616 6.6 7.5 6.6C8.384 6.6 9.1 5.884 9.1 5C9.1 4.116 8.384 3.4 7.5 3.4C6.616 3.4 5.9 4.116 5.9 5Z"), .line("M14.9 5C14.9 5.884 15.616 6.6 16.5 6.6C17.384 6.6 18.1 5.884 18.1 5C18.1 4.116 17.384 3.4 16.5 3.4C15.616 3.4 14.9 4.116 14.9 5Z"), .line("M5.5 21L5.5 15L4.5 15L6 9L9 9L10.5 15L9.5 15L9.5 21M14.5 21L14.5 9L18.5 9L18.5 21M12 3L12 21")], tile: Palette.navy)
        static let bed = WebIcon(width: 2.2, [.line("M3 19L3 6M3 15L21 15L21 19M21 15L21 12C21 10.343 19.657 9 18 9L11 9L11 15"), .line("M5 11C5 12.105 5.895 13 7 13C8.105 13 9 12.105 9 11C9 9.895 8.105 9 7 9C5.895 9 5 9.895 5 11Z")], tile: Palette.navy)
    }

    /// src/app/saved-places-ui.ts: home, work, a star, a journey
    enum Saved {
        static let home = WebIcon(width: 2.2, [.line("M4 11.5L12 5L20 11.5M6.5 9.5L6.5 19L17.5 19L17.5 9.5M10 19L10 14L14 14L14 19")], tile: Palette.navy)
        static let work = WebIcon(width: 2.2, [.line("M5.5 7.5L18.5 7.5C19.605 7.5 20.5 8.395 20.5 9.5L20.5 17.5C20.5 18.605 19.605 19.5 18.5 19.5L5.5 19.5C4.395 19.5 3.5 18.605 3.5 17.5L3.5 9.5C3.5 8.395 4.395 7.5 5.5 7.5Z"), .line("M9 7.5L9 5.5L15 5.5L15 7.5M3.5 12.5L20.5 12.5")], tile: Palette.navy)
        static let fav = WebIcon(width: 2.2, [.line("M12 4L14.4 9L19.7 9.6L15.7 13.3L16.8 18.6L12 16L7.2 18.6L8.3 13.3L4.3 9.6L9.6 9Z")], tile: Palette.sun, ink: Color(hex: 0x344D77))
        static let journey = WebIcon(width: 2.2, [.line("M7 4L17 4L17 20L12 16.2L7 20Z")], tile: Palette.navy)
    }

    /// The other signs in the results and the categories
    enum Search {
        static let route = WebIcon(width: 2.2, [.line("M3.8 18C3.8 19.215 4.785 20.2 6 20.2C7.215 20.2 8.2 19.215 8.2 18C8.2 16.785 7.215 15.8 6 15.8C4.785 15.8 3.8 16.785 3.8 18Z"), .line("M15.8 6C15.8 7.215 16.785 8.2 18 8.2C19.215 8.2 20.2 7.215 20.2 6C20.2 4.785 19.215 3.8 18 3.8C16.785 3.8 15.8 4.785 15.8 6Z"), .line("M8.2 18L15 18C16.657 18 18 16.657 18 15C18 13.343 16.657 12 15 12L9 12C7.343 12 6 10.657 6 9C6 7.343 7.343 6 9 6L15.8 6")], tile: Palette.navy)
        static let clock = WebIcon(width: 2.2, [.line("M3.5 12C3.5 16.694 7.306 20.5 12 20.5C16.694 20.5 20.5 16.694 20.5 12C20.5 7.306 16.694 3.5 12 3.5C7.306 3.5 3.5 7.306 3.5 12Z"), .line("M12 7.5L12 12L15 14")], tile: Palette.pressed, ink: Palette.barSecondary)
        static let remove = WebIcon(width: 2.2, [.line("M7 7L17 17M17 7L7 17")])
        static let fill = WebIcon(width: 2.2, [.line("M17 17L7.5 7.5M7 15L7 7L15 7")])
        static let onMap = WebIcon(width: 2.2, [.line("M9 4L3 6.5L3 20L9 17.5L15 20L21 17.5L21 4L15 6.5ZM9 4L9 17.5M15 6.5L15 20")])
        static let board = WebIcon(width: 2.2, [.line("M5.5 5L18.5 5C19.605 5 20.5 5.895 20.5 7L20.5 15C20.5 16.105 19.605 17 18.5 17L5.5 17C4.395 17 3.5 16.105 3.5 15L3.5 7C3.5 5.895 4.395 5 5.5 5Z"), .line("M7 9L11 9M7 13L14 13M15 9L17 9M9 21L15 21M12 17L12 21")], tile: Palette.navy)
    }

    /// index.html: over the map (the search bar, the menu, the round buttons, the credit)
    enum Bar {
        static let pin = WebIcon(box: CGRect(x: -2, y: -2, width: 30, height: 38), width: 2.4, [.line("M13 34C10 25 0 20 0 13C0 5.82 5.82 0 13 0C20.18 0 26 5.82 26 13C26 20 16 25 13 34Z"), .line("M8 13C8 15.761 10.239 18 13 18C15.761 18 18 15.761 18 13C18 10.239 15.761 8 13 8C10.239 8 8 10.239 8 13Z")])
        static let clear = WebIcon(box: CGRect(x: 0, y: 0, width: 10, height: 10), width: 2, [.line("M1.5 1.5L8.5 8.5M8.5 1.5L1.5 8.5")])
        static let plan = WebIcon(width: 2.4, [.line("M5.5 20L5.5 13.5C5.5 11.291 7.291 9.5 9.5 9.5L18.5 9.5"), .line("M14.5 5.5L18.5 9.5L14.5 13.5")], isAlong: true)
        static let swap = WebIcon(width: 2.4, [.line("M8 20L8 5M4.5 8.5L8 5L11.5 8.5M16 4L16 19M12.5 15.5L16 19L19.5 15.5")])
        static let chevron = WebIcon(box: CGRect(x: 0, y: 0, width: 12, height: 12), width: 2.4, [.line("M2.5 4.5L6 8L9.5 4.5")])
        static let plus = WebIcon(width: 2.4, [.line("M12 5L12 19M5 12L19 12")])
        static let options = WebIcon(width: 2.4, [.line("M3 7L7 7M11 7L21 7M3 17L13 17M17 17L21 17"), .line("M7 7C7 8.105 7.895 9 9 9C10.105 9 11 8.105 11 7C11 5.895 10.105 5 9 5C7.895 5 7 5.895 7 7Z"), .line("M13 17C13 18.105 13.895 19 15 19C16.105 19 17 18.105 17 17C17 15.895 16.105 15 15 15C13.895 15 13 15.895 13 17Z")])
        static let back = WebIcon(width: 2.4, [.line("M15 5L8 12L15 19")], isAlong: true)
        static let dots = WebIcon(width: 2.4, [.fill("M2.4 12C2.4 13.325 3.475 14.4 4.8 14.4C6.125 14.4 7.2 13.325 7.2 12C7.2 10.675 6.125 9.6 4.8 9.6C3.475 9.6 2.4 10.675 2.4 12Z"), .fill("M9.6 12C9.6 13.325 10.675 14.4 12 14.4C13.325 14.4 14.4 13.325 14.4 12C14.4 10.675 13.325 9.6 12 9.6C10.675 9.6 9.6 10.675 9.6 12Z"), .fill("M16.8 12C16.8 13.325 17.875 14.4 19.2 14.4C20.525 14.4 21.6 13.325 21.6 12C21.6 10.675 20.525 9.6 19.2 9.6C17.875 9.6 16.8 10.675 16.8 12Z")])
        static let close = WebIcon(width: 2.8, [.line("M6.5 6.5L17.5 17.5M17.5 6.5L6.5 17.5")])
        static let maps = WebIcon(box: CGRect(x: 0, y: 0, width: 24, height: 34), width: 2.4, [.line("M7 6L12 2.5L17 6", width: 2.1), .line("M20 18C20 23.5 12 31 12 31C12 31 4 23.5 4 18C4 13.582 7.582 10 12 10C16.418 10 20 13.582 20 18Z"), .line("M9 18C9 19.657 10.343 21 12 21C13.657 21 15 19.657 15 18C15 16.343 13.657 15 12 15C10.343 15 9 16.343 9 18Z")])
        static let satellite = WebIcon(width: 2.4, [.line("M12 2L22 7.5L12 13L2 7.5Z"), .line("M2 12L12 17.5L22 12M2 16.5L12 22L22 16.5")])
        static let events = WebIcon(width: 2.6, [.line("M6.5 5L17.5 5C19.157 5 20.5 6.343 20.5 8L20.5 17.5C20.5 19.157 19.157 20.5 17.5 20.5L6.5 20.5C4.843 20.5 3.5 19.157 3.5 17.5L3.5 8C3.5 6.343 4.843 5 6.5 5Z"), .line("M3.5 10L20.5 10M8 3L8 7M16 3L16 7"), .line("M8 14.5L8.01 14.5M12 14.5L12.01 14.5M16 14.5L16.01 14.5", width: 3.2)])
        static let addons = WebIcon(width: 2.4, [.line("M10 3.5L14 3.5L14 6C14 7.105 14.895 8 16 8C17.105 8 18 7.105 18 6L18 3.5L20.5 3.5L20.5 9.5L18 9.5C16.895 9.5 16 10.395 16 11.5C16 12.605 16.895 13.5 18 13.5L20.5 13.5L20.5 20.5L13.5 20.5L13.5 18C13.5 16.895 12.605 16 11.5 16C10.395 16 9.5 16.895 9.5 18L9.5 20.5L3.5 20.5L3.5 13.5L6 13.5C7.105 13.5 8 12.605 8 11.5C8 10.395 7.105 9.5 6 9.5L3.5 9.5L3.5 3.5L10 3.5Z")])
        static let settings = WebIcon(width: 2.4, [.line("M12.22 2L11.78 2C10.675 2 9.78 2.895 9.78 4L9.78 4.18C9.779 4.894 9.398 5.553 8.78 5.91L8.35 6.16C7.731 6.517 6.969 6.517 6.35 6.16L6.2 6.08C5.244 5.529 4.023 5.855 3.47 6.81L3.25 7.19C2.699 8.146 3.025 9.367 3.98 9.92L4.13 10.02C4.745 10.375 5.126 11.03 5.13 11.74L5.13 12.25C5.133 12.967 4.751 13.631 4.13 13.99L3.98 14.08C3.025 14.633 2.699 15.854 3.25 16.81L3.47 17.19C4.023 18.145 5.244 18.471 6.2 17.92L6.35 17.84C6.969 17.483 7.731 17.483 8.35 17.84L8.78 18.09C9.398 18.447 9.779 19.106 9.78 19.82L9.78 20C9.78 21.105 10.675 22 11.78 22L12.22 22C13.325 22 14.22 21.105 14.22 20L14.22 19.82C14.221 19.106 14.602 18.447 15.22 18.09L15.65 17.84C16.269 17.483 17.031 17.483 17.65 17.84L17.8 17.92C18.756 18.471 19.977 18.145 20.53 17.19L20.75 16.8C21.301 15.844 20.975 14.623 20.02 14.07L19.87 13.99C19.249 13.631 18.867 12.967 18.87 12.25L18.87 11.75C18.867 11.033 19.249 10.369 19.87 10.01L20.02 9.92C20.975 9.367 21.301 8.146 20.75 7.19L20.53 6.81C19.977 5.855 18.756 5.529 17.8 6.08L17.65 6.16C17.031 6.517 16.269 6.517 15.65 6.16L15.22 5.91C14.602 5.553 14.221 4.894 14.22 4.18L14.22 4C14.22 2.895 13.325 2 12.22 2Z"), .line("M9 12C9 13.657 10.343 15 12 15C13.657 15 15 13.657 15 12C15 10.343 13.657 9 12 9C10.343 9 9 10.343 9 12Z")])
        static let views = WebIcon(width: 2.4, [.line("M12 3.5L20.5 8L12 12.5L3.5 8Z"), .line("M3.5 12L12 16.5L20.5 12M3.5 16L12 20.5L20.5 16")])
        static let north = WebIcon(width: 2.4, [.fill("M12 2.5L16 12L8 12Z", color: Color(hex: 0xE5484D)), .fill("M12 21.5L8 12L16 12Z", opacity: 0.45)])
        static let locate = WebIcon(width: 2.3, [.line("M19.5 4.5L4.5 11L11.1 12.9L13 19.5Z")], cap: .butt)
        static let closePage = WebIcon(box: CGRect(x: 0, y: 0, width: 14, height: 14), width: 2.4, [.line("M2.5 2.5L11.5 11.5M11.5 2.5L2.5 11.5")])
        static let find = WebIcon(width: 2.4, [.line("M4 10.5C4 14.09 6.91 17 10.5 17C14.09 17 17 14.09 17 10.5C17 6.91 14.09 4 10.5 4C6.91 4 4 6.91 4 10.5Z"), .line("M15.5 15.5L20.5 20.5")])
    }

    /// index.html: the rows of the settings by their titles, with the colour of their tiles
    enum Settings {
        static let language = WebIcon(width: 2.1, [.line("M3.5 12C3.5 16.694 7.306 20.5 12 20.5C16.694 20.5 20.5 16.694 20.5 12C20.5 7.306 16.694 3.5 12 3.5C7.306 3.5 3.5 7.306 3.5 12Z"), .line("M3.5 12L20.5 12M12 3.5C14.4 5.9 15.5 8.7 15.5 12C15.5 15.3 14.4 18.1 12 20.5C9.6 18.1 8.5 15.3 8.5 12C8.5 8.7 9.6 5.9 12 3.5Z")], tile: Palette.navy)
        static let addOns = WebIcon(width: 2.1, [.line("M10 3.5L14 3.5L14 6C14 7.105 14.895 8 16 8C17.105 8 18 7.105 18 6L18 3.5L20.5 3.5L20.5 9.5L18 9.5C16.895 9.5 16 10.395 16 11.5C16 12.605 16.895 13.5 18 13.5L20.5 13.5L20.5 20.5L13.5 20.5L13.5 18C13.5 16.895 12.605 16 11.5 16C10.395 16 9.5 16.895 9.5 18L9.5 20.5L3.5 20.5L3.5 13.5L6 13.5C7.105 13.5 8 12.605 8 11.5C8 10.395 7.105 9.5 6 9.5L3.5 9.5L3.5 3.5L10 3.5Z")], tile: Palette.rose)
        static let halfFareTravelcard = WebIcon(width: 2.1, [.line("M5.5 5L18.5 5C20.157 5 21.5 6.343 21.5 8L21.5 16C21.5 17.657 20.157 19 18.5 19L5.5 19C3.843 19 2.5 17.657 2.5 16L2.5 8C2.5 6.343 3.843 5 5.5 5Z"), .line("M3 10L21 10M6 15L10 15")], tile: Palette.navy)
        static let newToSwitzerland = WebIcon(width: 2.1, [.line("M5 5L19 5C20.105 5 21 5.895 21 7L21 15C21 16.105 20.105 17 19 17L11 17L7 20.5L7 17L5 17C3.895 17 3 16.105 3 15L3 7C3 5.895 3.895 5 5 5Z")], tile: Palette.navy)
        static let rememberSearches = WebIcon(width: 2.1, [.line("M4.5 12C4.497 15.578 7.022 18.66 10.531 19.361C14.04 20.062 17.555 18.187 18.927 14.882C20.299 11.577 19.145 7.763 16.171 5.773C13.197 3.783 9.232 4.171 6.7 6.7L4.5 9M4.5 4.5L4.5 9L9 9"), .line("M12 8L12 12L15 14")], tile: Palette.navy)
        static let stairsAndAccess = WebIcon(width: 2.1, [.line("M3.5 19.5L8.5 19.5L8.5 15L13 15L13 10.5L17.5 10.5L17.5 6L20.5 6")], tile: Palette.navy)
        static let lessTimeOutside = WebIcon(width: 2.1, [.line("M10 13.8L10 5.5C10 4.395 10.895 3.5 12 3.5C13.105 3.5 14 4.395 14 5.5L14 13.8C15.568 14.705 16.332 16.551 15.864 18.299C15.395 20.048 13.81 21.264 12 21.264C10.19 21.264 8.605 20.048 8.136 18.299C7.668 16.551 8.432 14.705 10 13.8Z"), .line("M12 16.5L12 9")], tile: Palette.navy)
        static let hills = WebIcon(width: 2.1, [.line("M2.5 19.5L9 8.5L13 15L15.5 11.5L21.5 19.5Z")], tile: Palette.tang)
        static let extraChangeTime = WebIcon(width: 2.1, [.line("M3.5 12C3.5 16.694 7.306 20.5 12 20.5C16.694 20.5 20.5 16.694 20.5 12C20.5 7.306 16.694 3.5 12 3.5C7.306 3.5 3.5 7.306 3.5 12Z"), .line("M12 7.5L12 12L15 14")], tile: Palette.tang)
        static let maximumWalk = WebIcon(width: 2.1, [.line("M11.2 4C11.2 4.994 12.006 5.8 13 5.8C13.994 5.8 14.8 4.994 14.8 4C14.8 3.006 13.994 2.2 13 2.2C12.006 2.2 11.2 3.006 11.2 4Z"), .line("M12.5 8L10 13.5L13.5 16.5L13.5 21M10 13.5L7 21M12.5 8L15.5 11.5L18.5 12M12.5 8L9 9.5L7.5 12.5")], tile: Palette.sun, ink: Color(hex: 0x344D77))
        static let vibrateBeforeYourStop = WebIcon(width: 2.1, [.line("M10 3.5L14 3.5C15.105 3.5 16 4.395 16 5.5L16 18.5C16 19.605 15.105 20.5 14 20.5L10 20.5C8.895 20.5 8 19.605 8 18.5L8 5.5C8 4.395 8.895 3.5 10 3.5Z"), .line("M4.5 9L4.5 15M19.5 9L19.5 15M2 10.5L2 13.5M22 10.5L22 13.5")], tile: Palette.rose)
        static let tripOnTheLockScreen = WebIcon(width: 2.1, [.line("M8.5 2.5L15.5 2.5C16.881 2.5 18 3.619 18 5L18 19C18 20.381 16.881 21.5 15.5 21.5L8.5 21.5C7.119 21.5 6 20.381 6 19L6 5C6 3.619 7.119 2.5 8.5 2.5Z"), .line("M9 7.5L15 7.5M9 11L15 11M9 14.5L12 14.5")], tile: Palette.rose)
        static let adjustToHowIWalk = WebIcon(width: 2.1, [.line("M4 17L9 12L13 15L20 7M15 7L20 7L20 12")], tile: Palette.navy)
        static let train = WebIcon(width: 2.1, [.line("M8 3L16 3C17.657 3 19 4.343 19 6L19 14C19 15.657 17.657 17 16 17L8 17C6.343 17 5 15.657 5 14L5 6C5 4.343 6.343 3 8 3Z"), .line("M5 10L19 10M8.5 21L10.5 17M15.5 21L13.5 17M9 13.5L9.01 13.5M15 13.5L15.01 13.5")], tile: Palette.rose)
        static let tram = WebIcon(width: 2.1, [.line("M7.5 6L16.5 6C17.881 6 19 7.119 19 8.5L19 15.5C19 16.881 17.881 18 16.5 18L7.5 18C6.119 18 5 16.881 5 15.5L5 8.5C5 7.119 6.119 6 7.5 6Z"), .line("M5 12L19 12M12 6L12 3M8.5 3L15.5 3M9 21L10.5 18M15 21L13.5 18")], tile: Palette.tang)
        static let bus = WebIcon(width: 2.1, [.line("M6.5 4L17.5 4C18.881 4 20 5.119 20 6.5L20 15.5C20 16.881 18.881 18 17.5 18L6.5 18C5.119 18 4 16.881 4 15.5L4 6.5C4 5.119 5.119 4 6.5 4Z"), .line("M4 11L20 11M7.5 18L7.5 20.5M16.5 18L16.5 20.5M7.5 14.5L7.51 14.5M16.5 14.5L16.51 14.5")], tile: Palette.navy)
        static let boat = WebIcon(width: 2.1, [.line("M3 18C4.5 19.2 6 19.2 7.5 18C9 16.8 10.5 16.8 12 18C13.5 19.2 15 19.2 16.5 18C18 16.8 19.5 16.8 21 18M5 14.5L4 10L20 10L19 14.5M8 10L8 6.5L16 6.5L16 10M12 6.5L12 3.5")], tile: Palette.sun, ink: Color(hex: 0x344D77))
        static let cableCarAndFunicular = WebIcon(width: 2.1, [.line("M3 4L21 8M12 6L12 10"), .line("M7.5 10L16.5 10C17.881 10 19 11.119 19 12.5L19 17.5C19 18.881 17.881 20 16.5 20L7.5 20C6.119 20 5 18.881 5 17.5L5 12.5C5 11.119 6.119 10 7.5 10Z"), .line("M5 15L19 15")], tile: Palette.rose)
        static let darkMode = WebIcon(width: 2.1, [.line("M11.73 3.51C7.106 3.654 3.447 7.468 3.495 12.094C3.542 16.719 7.281 20.458 11.906 20.505C16.532 20.553 20.346 16.894 20.49 12.27C17.976 13.571 14.909 13.095 12.907 11.093C10.905 9.091 10.429 6.024 11.73 3.51Z")], tile: Palette.navy)
        static let liveVehicles = WebIcon(width: 2.1, [.line("M9 12C9 13.657 10.343 15 12 15C13.657 15 15 13.657 15 12C15 10.343 13.657 9 12 9C10.343 9 9 10.343 9 12Z"), .line("M6.3 6.3C4.773 7.804 3.913 9.857 3.913 12C3.913 14.143 4.773 16.196 6.3 17.7M17.7 6.3C19.227 7.804 20.087 9.857 20.087 12C20.087 14.143 19.227 16.196 17.7 17.7")], tile: Palette.navy)
        static let yourRouteIn3DWhenTilted = WebIcon(width: 2.1, [.line("M3 18L12 13L21 18M5 17L5 8L12 4L19 8L19 17M12 4L12 13")], tile: Palette.navy)
        static let buildingsIn3D = WebIcon(width: 2.1, [.line("M3 20L21 20M5 20L5 9L10 6L10 20M10 20L10 4L19 8L19 20M13 10L16 10M13 14L16 14")], tile: Palette.navy)
        static let turnTheMapWithTwoFingers = WebIcon(width: 2.1, [.line("M20 12C19.997 15.816 17.299 19.099 13.555 19.841C9.811 20.583 6.065 18.577 4.607 15.05C3.149 11.523 4.385 7.458 7.56 5.339C10.734 3.221 14.963 3.64 17.66 6.34M20 4L20 8.5L15.5 8.5")], tile: Palette.navy)
        static let experimentalAlternativeSettings = WebIcon(width: 2.1, [.line("M8 6L16 6C19.314 6 22 8.686 22 12L22 12C22 15.314 19.314 18 16 18L8 18C4.686 18 2 15.314 2 12L2 12C2 8.686 4.686 6 8 6Z"), .line("M7 12L7.01 12M11 12L13 12M17 12L17.01 12")], tile: Palette.navy)
        static let developerMode = WebIcon(width: 2.1, [.line("M8.5 7L3.5 12L8.5 17M15.5 7L20.5 12L15.5 17")], tile: Color(hex: 0x8E8E93))
        static let mapLayers = WebIcon(width: 2.1, [.line("M12 21C12 21 5.5 15 5.5 10C5.5 6.41 8.41 3.5 12 3.5C15.59 3.5 18.5 6.41 18.5 10C18.5 15 12 21 12 21Z"), .line("M9.7 10C9.7 11.27 10.73 12.3 12 12.3C13.27 12.3 14.3 11.27 14.3 10C14.3 8.73 13.27 7.7 12 7.7C10.73 7.7 9.7 8.73 9.7 10Z")], tile: Palette.rose)
        static let chevron = WebIcon(width: 2.1, [.line("M9 5L16 12L9 19")], isAlong: true)
        static let minus = WebIcon(box: CGRect(x: 0, y: 0, width: 16, height: 16), width: 2.1, [.line("M3 8L13 8")])
        static let plus = WebIcon(box: CGRect(x: 0, y: 0, width: 16, height: 16), width: 2.1, [.line("M3 8L13 8M8 3L8 13")])
        static let lock = WebIcon(width: 2.1, [.line("M7.5 10.5L16.5 10.5C17.881 10.5 19 11.619 19 13L19 18C19 19.381 17.881 20.5 16.5 20.5L7.5 20.5C6.119 20.5 5 19.381 5 18L5 13C5 11.619 6.119 10.5 7.5 10.5Z"), .line("M8 10.5L8 7.5C8 5.291 9.791 3.5 12 3.5C14.209 3.5 16 5.291 16 7.5L16 10.5")])
    }

    /// src/extensions/runtime.ts: the add-ons by their ids
    enum Addon {
        static let station3d = WebIcon(width: 2.1, [.line("M12 3L20 7.5L20 16.5L12 21L4 16.5L4 7.5ZM4 7.5L12 12L20 7.5M12 12L12 21")], tile: Palette.navy)
        static let ar = WebIcon(width: 2.1, [.line("M4 8L4 6C4 4.895 4.895 4 6 4L8 4M16 4L18 4C19.105 4 20 4.895 20 6L20 8M20 16L20 18C20 19.105 19.105 20 18 20L16 20M8 20L6 20C4.895 20 4 19.105 4 18L4 16M12 9C10.343 9 9 10.343 9 12C9 13.657 10.343 15 12 15C13.657 15 15 13.657 15 12C15 10.343 13.657 9 12 9Z")], tile: Palette.rose)
        static let events = WebIcon(width: 2.1, [.line("M3.5 5L20.5 5L20.5 20.5L3.5 20.5ZM3.5 10L20.5 10M8 3L8 7M16 3L16 7")], tile: Palette.tang)
        static let places = WebIcon(width: 2.1, [.line("M12 21C12 21 5.5 15 5.5 10C5.5 6.41 8.41 3.5 12 3.5C15.59 3.5 18.5 6.41 18.5 10C18.5 15 12 21 12 21ZM12 7.7C10.73 7.7 9.7 8.73 9.7 10C9.7 11.27 10.73 12.3 12 12.3C13.27 12.3 14.3 11.27 14.3 10C14.3 8.73 13.27 7.7 12 7.7Z")], tile: Palette.rose)
        static let fares = WebIcon(width: 2.1, [.line("M2.5 5L21.5 5L21.5 19L2.5 19ZM3 10L21 10M6 15L10 15")], tile: Palette.navy)
        static let hiking = WebIcon(width: 2.1, [.line("M2.5 19.5L9 8.5L13.5 15.5L16 12L21.5 19.5ZM9 8.5L9 3.5L12.5 5L9 6.5")], tile: Palette.sun, ink: Color(hex: 0x344D77))
        static let ski = WebIcon(width: 2.1, [.line("M3 20L9.5 10L13 15L15.5 11.5L21 20ZM3 7L21 3M9 5.7L9 8.7M15 4.4L15 7.4")], tile: Palette.navy)
        static let mtb = WebIcon(width: 2.1, [.line("M2 16C2 17.933 3.567 19.5 5.5 19.5C7.433 19.5 9 17.933 9 16C9 14.067 7.433 12.5 5.5 12.5C3.567 12.5 2 14.067 2 16M15 16C15 17.933 16.567 19.5 18.5 19.5C20.433 19.5 22 17.933 22 16C22 14.067 20.433 12.5 18.5 12.5C16.567 12.5 15 14.067 15 16M5.5 16L9.5 8.5L15.5 8.5L18.5 16M9.5 8.5L12 16L5.5 16M12 16L15.5 8.5M15.5 8.5L14.7 5.5L17 5.5M8 8.5L11 8.5")], tile: Palette.navy)
    }

    /// src/extensions: the add-ons' own settings, with the colour of their tiles
    enum Preference {
        static let firstPerson = WebIcon(width: 2.1, [.line("M2.5 12C2.5 12 6 5.5 12 5.5C18 5.5 21.5 12 21.5 12C21.5 12 18 18.5 12 18.5C6 18.5 2.5 12 2.5 12ZM12 9.5C10.619 9.5 9.5 10.619 9.5 12C9.5 13.381 10.619 14.5 12 14.5C13.381 14.5 14.5 13.381 14.5 12C14.5 10.619 13.381 9.5 12 9.5Z")], tile: Palette.navy)
        static let lowVision = WebIcon(width: 2.1, [.line("M2.5 12C2.5 12 6 5.5 12 5.5C18 5.5 21.5 12 21.5 12C21.5 12 18 18.5 12 18.5C6 18.5 2.5 12 2.5 12ZM12 9C10.343 9 9 10.343 9 12C9 13.657 10.343 15 12 15C13.657 15 15 13.657 15 12C15 10.343 13.657 9 12 9Z")], tile: Palette.rose)
        static let women = WebIcon(width: 2.1, [.line("M12 4C10.067 4 8.5 5.567 8.5 7.5C8.5 9.433 10.067 11 12 11C13.933 11 15.5 9.433 15.5 7.5C15.5 5.567 13.933 4 12 4ZM5 20.5C5 16.634 8.134 13.5 12 13.5C15.866 13.5 19 16.634 19 20.5")], tile: Palette.rose)
        static let tripHistory = WebIcon(width: 2.1, [.line("M3 6L21 6L21 10C19.895 10 19 10.895 19 12C19 13.105 19.895 14 21 14L21 18L3 18L3 14C4.105 14 5 13.105 5 12C5 10.895 4.105 10 3 10ZM15 7L15 9M15 12L15 13M15 16L15 17")], tile: Palette.navy)
        static let lifts = WebIcon(width: 2.1, [.line("M12 3C7.029 3 3 7.029 3 12C3 16.971 7.029 21 12 21C16.971 21 21 16.971 21 12C21 7.029 16.971 3 12 3ZM12 7L12 12L15 14")], tile: Palette.navy)
        static let speed = WebIcon(width: 2.1, [.line("M4 17C4 12.582 7.582 9 12 9C16.418 9 20 12.582 20 17M12 17L16 12")], tile: Palette.navy)
    }

    /// src/extensions/events: the kinds of events
    enum Event {
        static let language = WebIcon(width: 2, [.line("M5 5L19 5C20.105 5 21 5.895 21 7L21 15C21 16.105 20.105 17 19 17L11 17L7 20.5L7 17L5 17C3.895 17 3 16.105 3 15L3 7C3 5.895 3.895 5 5 5Z")], tile: Color(hex: 0x344D77))
        static let food = WebIcon(width: 2, [.line("M7 3L7 10C7 11.105 7.895 12 9 12C10.105 12 11 11.105 11 10L11 3M9 10L9 21M16 21L16 3C14 4.5 13 7 13 10L16 10")], tile: Color(hex: 0xFF7241))
        static let legal = WebIcon(width: 2, [.line("M12 4L12 20M7 20L17 20M5 7L19 7M5 7L2.5 13C2.5 14.381 3.619 15.5 5 15.5C6.381 15.5 7.5 14.381 7.5 13ZM19 7L16.5 13C16.5 14.381 17.619 15.5 19 15.5C20.381 15.5 21.5 14.381 21.5 13Z")], tile: Color(hex: 0x344D77))
        static let jobs = WebIcon(width: 2, [.line("M4 8L20 8L20 19L4 19ZM9 8L9 5.5L15 5.5L15 8M4 13L20 13")], tile: Color(hex: 0x344D77))
        static let workshop = WebIcon(width: 2, [.line("M4 16L3 21L8 20L20 8L16 4ZM13 7L17 11")], tile: Color(hex: 0xC55A82))
        static let community = WebIcon(width: 2, [.line("M12 20C12 20 4.5 15.4 4.5 9.8C4.541 8.028 5.689 6.473 7.371 5.912C9.052 5.352 10.904 5.907 12 7.3C13.096 5.907 14.948 5.352 16.629 5.912C18.311 6.473 19.459 8.028 19.5 9.8C19.5 15.4 12 20 12 20Z")], tile: Color(hex: 0xC55A82))
        static let sport = WebIcon(width: 2, [.line("M12 3C7.029 3 3 7.029 3 12C3 16.971 7.029 21 12 21C16.971 21 21 16.971 21 12C21 7.029 16.971 3 12 3ZM12 8L15.8 10.8L14.3 15.3L9.7 15.3L8.2 10.8Z")], tile: Color(hex: 0xFFD34B), ink: Color(hex: 0x344D77))
        static let kids = WebIcon(width: 2, [.line("M3 6L9 6C10.657 6 12 7.343 12 9L12 20C12 18.619 10.881 17.5 9.5 17.5L3 17.5ZM21 6L15 6C13.343 6 12 7.343 12 9L12 20C12 18.619 13.119 17.5 14.5 17.5L21 17.5Z")], tile: Color(hex: 0xFFD34B), ink: Color(hex: 0x344D77))
        static let health = WebIcon(width: 2, [.line("M12 5L12 19M5 12L19 12")], tile: Color(hex: 0xFF7241))
    }

    /// src/extensions/events: the rows of an event's page
    enum EventPage {
        static let time = WebIcon(width: 2.4, [.line("M6.5 5L17.5 5C19.157 5 20.5 6.343 20.5 8L20.5 17.5C20.5 19.157 19.157 20.5 17.5 20.5L6.5 20.5C4.843 20.5 3.5 19.157 3.5 17.5L3.5 8C3.5 6.343 4.843 5 6.5 5Z"), .line("M3.5 10L20.5 10M8 3L8 7M16 3L16 7")])
        static let place = WebIcon(width: 2.4, [.line("M12 21C12 21 5.5 15 5.5 10C5.5 6.41 8.41 3.5 12 3.5C15.59 3.5 18.5 6.41 18.5 10C18.5 15 12 21 12 21Z"), .line("M9.7 10C9.7 11.27 10.73 12.3 12 12.3C13.27 12.3 14.3 11.27 14.3 10C14.3 8.73 13.27 7.7 12 7.7C10.73 7.7 9.7 8.73 9.7 10Z")])
        static let cost = WebIcon(width: 2.4, [.line("M4 7C4 5.895 4.895 5 6 5L18 5C19.105 5 20 5.895 20 7L20 9.5C18.619 9.5 17.5 10.619 17.5 12C17.5 13.381 18.619 14.5 20 14.5L20 17C20 18.105 19.105 19 18 19L6 19C4.895 19 4 18.105 4 17L4 14.5C5.381 14.5 6.5 13.381 6.5 12C6.5 10.619 5.381 9.5 4 9.5ZM14 6.5L14 8M14 11.25L14 12.75M14 16L14 17.5")])
    }

    /// src/extensions/hiking: a hike's card, beside those of a place's
    enum Hike {
        static let file = WebIcon(width: 2.2, [.line("M14 3L7 3C5.895 3 5 3.895 5 5L5 19C5 20.105 5.895 21 7 21L17 21C18.105 21 19 20.105 19 19L19 8ZM14 3L14 8L19 8M12 18L12 12M9 15L12 18L15 15")])
        static let swap = WebIcon(width: 2.2, [.line("M7 4L7 20M4 7L7 4L10 7M17 20L17 4M14 17L17 20L20 17")])
        static let trash = WebIcon(width: 2.2, [.line("M4 7L20 7M9 7L9 4L15 4L15 7M6 7L7 20L17 20L18 7")])
    }

    /// src/extensions/ski and mtb: on the slopes and the trails
    enum Sport {
        static let ski = WebIcon(width: 2, [.line("M3 20L9.5 10L13 15L15.5 11.5L21 20ZM3 7L21 3")])
        static let bike = WebIcon(width: 2, [.line("M2 16C2 17.933 3.567 19.5 5.5 19.5C7.433 19.5 9 17.933 9 16C9 14.067 7.433 12.5 5.5 12.5C3.567 12.5 2 14.067 2 16M15 16C15 17.933 16.567 19.5 18.5 19.5C20.433 19.5 22 17.933 22 16C22 14.067 20.433 12.5 18.5 12.5C16.567 12.5 15 14.067 15 16M5.5 16L9.5 8.5L15.5 8.5L18.5 16M9.5 8.5L12 16L5.5 16M12 16L15.5 8.5")])
        static let map = WebIcon(width: 2.3, [.line("M3 6.5L9 4L15 6.5L21 4L21 17.5L15 20L9 17.5L3 20ZM9 4L9 17.5M15 6.5L15 20")])
        static let close = WebIcon(width: 2.8, [.line("M6.5 6.5L17.5 17.5M17.5 6.5L6.5 17.5")])
    }

    /// src/app/place-sheet.ts: a place's sheet
    enum Card {
        static let back = WebIcon(width: 2.2, [.line("M15 5L8 12L15 19")], isAlong: true)
        static let close = WebIcon(width: 2.2, [.line("M6 6L18 18M18 6L6 18")])
        static let go = WebIcon(width: 2.2, [.line("M12 3L20 11L12 19M20 11L4 11")], isAlong: true)
        static let start = WebIcon(width: 2.2, [.line("M8.5 12C8.5 13.933 10.067 15.5 12 15.5C13.933 15.5 15.5 13.933 15.5 12C15.5 10.067 13.933 8.5 12 8.5C10.067 8.5 8.5 10.067 8.5 12Z"), .line("M12 2.5L12 5.5M12 18.5L12 21.5M2.5 12L5.5 12M18.5 12L21.5 12")])
        static let phone = WebIcon(width: 2.2, [.line("M5 4L9 4L11 9L8.5 10.5C9.571 12.672 11.328 14.429 13.5 15.5L15 13L20 15L20 19C20 20.105 19.105 21 18 21C9.928 20.509 3.491 14.072 3 6C3 4.895 3.895 4 5 4Z")])
        static let web = WebIcon(width: 2.2, [.line("M3 12C3 16.971 7.029 21 12 21C16.971 21 21 16.971 21 12C21 7.029 16.971 3 12 3C7.029 3 3 7.029 3 12Z"), .line("M3 12L21 12M12 3C14.5 5.6 15.8 8.6 15.8 12C15.8 15.4 14.5 18.4 12 21C9.5 18.4 8.2 15.4 8.2 12C8.2 8.6 9.5 5.6 12 3Z")])
        static let clock = WebIcon(width: 2.2, [.line("M3 12C3 16.971 7.029 21 12 21C16.971 21 21 16.971 21 12C21 7.029 16.971 3 12 3C7.029 3 3 7.029 3 12Z"), .line("M12 7L12 12L15 14")])
        static let pin = WebIcon(width: 2.2, [.line("M12 21C12 21 5.5 15 5.5 10C5.5 6.41 8.41 3.5 12 3.5C15.59 3.5 18.5 6.41 18.5 10C18.5 15 12 21 12 21Z"), .line("M9.7 10C9.7 11.27 10.73 12.3 12 12.3C13.27 12.3 14.3 11.27 14.3 10C14.3 8.73 13.27 7.7 12 7.7C10.73 7.7 9.7 8.73 9.7 10Z")])
        static let wheel = WebIcon(width: 2.2, [.line("M9.4 4.5C9.4 5.384 10.116 6.1 11 6.1C11.884 6.1 12.6 5.384 12.6 4.5C12.6 3.616 11.884 2.9 11 2.9C10.116 2.9 9.4 3.616 9.4 4.5Z"), .line("M11 7.5L11 13.5L16 13.5L18.5 18.5M11 10.5L16 10.5M8 11.5C5.83 12.322 4.511 14.529 4.814 16.829C5.117 19.13 6.964 20.92 9.273 21.151C11.582 21.382 13.746 19.995 14.5 17.8")])
    }

    /// src/map-layers.ts and src/app/search-places.ts: places on the map
    enum Glyph {
        static let calendar = WebIcon(width: 2, [.line("M6.5 5L17.5 5C19.157 5 20.5 6.343 20.5 8L20.5 17.5C20.5 19.157 19.157 20.5 17.5 20.5L6.5 20.5C4.843 20.5 3.5 19.157 3.5 17.5L3.5 8C3.5 6.343 4.843 5 6.5 5ZM3.5 10L20.5 10M8 3L8 7M16 3L16 7")])
        static let cross = WebIcon(width: 2, [.line("M12 5L12 19M5 12L19 12")])
        static let wc = WebIcon(width: 2, [.line("M2.5 8L4.7 16L7 10.5L9.3 16L11.5 8M20.5 8.8C18.85 7.562 16.529 7.783 15.141 9.308C13.753 10.834 13.753 13.166 15.141 14.692C16.529 16.217 18.85 16.438 20.5 15.2")])
        static let drop = WebIcon(width: 2, [.line("M12 3.5C12 3.5 6 10.1 6 14.5C6 17.814 8.686 20.5 12 20.5C15.314 20.5 18 17.814 18 14.5C18 10.1 12 3.5 12 3.5Z")])
        static let hospital = WebIcon(width: 2, [.line("M7 5L7 19M17 5L17 19M7 12L17 12")])
        static let sign = WebIcon(width: 2, [.line("M12 3L12 21M6 5L17 5L19.5 7.5L17 10L6 10Z")])
        static let bolt = WebIcon(width: 2, [.line("M13 3L5 13.5L11 13.5L10 21L18 10.5L12 10.5Z")])
        static let aed = WebIcon(width: 2, [.line("M12 20C12 20 4.5 15.4 4.5 9.8C4.541 8.028 5.689 6.473 7.371 5.912C9.052 5.352 10.904 5.907 12 7.3C13.096 5.907 14.948 5.352 16.629 5.912C18.311 6.473 19.459 8.028 19.5 9.8C19.5 15.4 12 20 12 20ZM12.8 9.5L10.5 12.7L13.5 12.7L11.2 16")])
        static let tooth = WebIcon(width: 2, [.line("M7.5 4.5C5 4.5 4 6.7 4.5 9C5.1 11.6 6 13 6.4 16C6.7 18.3 7.5 19.5 8.4 19.5C9.8 19.5 9.7 15 12 15C14.3 15 14.2 19.5 15.6 19.5C16.5 19.5 17.3 18.3 17.6 16C18 13 18.9 11.6 19.5 9C20 6.7 19 4.5 16.5 4.5C14.6 4.5 13.9 5.6 12 5.6C10.1 5.6 9.4 4.5 7.5 4.5Z")])
        static let phone = WebIcon(width: 2, [.line("M5 4L8.5 4L10 8.5L7.8 9.8C8.916 12.753 11.247 15.084 14.2 16.2L15.5 14L20 15.5L20 19C20.001 19.416 19.829 19.813 19.526 20.098C19.223 20.382 18.815 20.528 18.4 20.5C10.402 19.967 4.033 13.598 3.5 5.6C3.472 5.185 3.618 4.777 3.902 4.474C4.187 4.171 4.584 3.999 5 4Z")])
        static let shield = WebIcon(width: 2, [.line("M12 3L19 6L19 11C19 15.5 16 19.2 12 21C8 19.2 5 15.5 5 11L5 6Z")])
        static let info = WebIcon(width: 2, [.line("M12 3C7.029 3 3 7.029 3 12C3 16.971 7.029 21 12 21C16.971 21 21 16.971 21 12C21 7.029 16.971 3 12 3ZM12 11L12 16.5M12 7.5L12.01 7.5")])
        static let people = WebIcon(width: 2, [.line("M9 11C10.767 11 12.2 9.567 12.2 7.8C12.2 6.033 10.767 4.6 9 4.6C7.233 4.6 5.8 6.033 5.8 7.8C5.8 9.567 7.233 11 9 11ZM3 20C3 16.686 5.686 14 9 14C12.314 14 15 16.686 15 20M16 11C17.657 11 19 9.657 19 8C19 6.343 17.657 5 16 5M18.5 20C18.501 17.855 17.358 15.872 15.5 14.8")])
        static let heart = WebIcon(width: 2, [.line("M12 20C12 20 4.5 15.4 4.5 9.8C4.541 8.028 5.689 6.473 7.371 5.912C9.052 5.352 10.904 5.907 12 7.3C13.096 5.907 14.948 5.352 16.629 5.912C18.311 6.473 19.459 8.028 19.5 9.8C19.5 15.4 12 20 12 20Z")])
        static let mail = WebIcon(width: 2, [.line("M3.5 6.5L20.5 6.5L20.5 17.5L3.5 17.5ZM3.5 7L12 13.5L20.5 7")])
        static let building = WebIcon(width: 2, [.line("M3 20L21 20M5 20L5 10M9.5 20L9.5 10M14.5 20L14.5 10M19 20L19 10M3 10L21 10L12 4Z")])
        static let briefcase = WebIcon(width: 2, [.line("M4 8L20 8L20 19L4 19ZM9 8L9 5.5L15 5.5L15 8M4 13L20 13")])
        static let book = WebIcon(width: 2, [.line("M3 6L9 6C10.657 6 12 7.343 12 9L12 20C12 18.619 10.881 17.5 9.5 17.5L3 17.5ZM21 6L15 6C13.343 6 12 7.343 12 9L12 20C12 18.619 13.119 17.5 14.5 17.5L21 17.5Z")])
        static let glass = WebIcon(width: 2, [.line("M6 4L18 4L12 12ZM12 12L12 20M8 20L16 20")])
        static let wifi = WebIcon(width: 2, [.line("M4.5 9.5C6.475 7.484 9.178 6.348 12 6.348C14.822 6.348 17.525 7.484 19.5 9.5M7.5 12.6C8.685 11.391 10.307 10.709 12 10.709C13.693 10.709 15.315 11.391 16.5 12.6M10.4 15.6C11.292 14.736 12.708 14.736 13.6 15.6M12 19L12.01 19")])
        static let brush = WebIcon(width: 2, [.line("M4 16L3 21L8 20L20 8L16 4ZM13 7L17 11")])
        static let plug = WebIcon(width: 2, [.line("M9 3L9 8M15 3L15 8M6 8L18 8L18 11C18 14.314 15.314 17 12 17C8.686 17 6 14.314 6 11ZM12 17L12 21")])
        static let lock = WebIcon(width: 2, [.line("M6 11L18 11L18 20L6 20ZM8.5 11L8.5 8C8.5 6.067 10.067 4.5 12 4.5C13.933 4.5 15.5 6.067 15.5 8L15.5 11")])
        static let fork = WebIcon(width: 2, [.line("M7 3L7 10C7 11.105 7.895 12 9 12C10.105 12 11 11.105 11 10L11 3M9 10L9 21M16 21L16 3C14 4.5 13 7 13 10L16 10")])
        static let icecream = WebIcon(width: 2, [.line("M7.5 10C7.5 7.515 9.515 5.5 12 5.5C14.485 5.5 16.5 7.515 16.5 10ZM7.5 10L12 21L16.5 10")])
        static let cup = WebIcon(width: 2, [.line("M4 9L16 9L16 14C16 16.761 13.761 19 11 19L9 19C6.239 19 4 16.761 4 14ZM16 10.5L17.5 10.5C18.881 10.5 20 11.619 20 13C20 14.381 18.881 15.5 17.5 15.5L16 15.5M8 3.5L8 6M12 3.5L12 6")])
        static let bag = WebIcon(width: 2, [.line("M5 8L19 8L18 20.5L6 20.5ZM9 8L9 6.5C9 4.843 10.343 3.5 12 3.5C13.657 3.5 15 4.843 15 6.5L15 8")])
        static let cart = WebIcon(width: 2, [.line("M3 4L5.5 4L7.7 14.5L18.3 14.5L20 7.5L6.5 7.5M9.5 19.5L9.51 19.5M17 19.5L17.01 19.5")])
        static let bench = WebIcon(width: 2, [.line("M4 9L20 9M3 13L21 13M6 13L6 19M18 13L18 19M6 9L6 13M18 9L18 13")])
        static let stall = WebIcon(width: 2, [.line("M3 9L5 4L19 4L21 9ZM3 9C3 10.657 4.343 12 6 12C7.657 12 9 10.657 9 9C9 10.657 10.343 12 12 12C13.657 12 15 10.657 15 9C15 10.657 16.343 12 18 12C19.657 12 21 10.657 21 9M5 12L5 20L19 20L19 12")])
        static let shelter = WebIcon(width: 2, [.line("M3 10L12 4L21 10M6 8L6 20M18 8L18 20M9 15L15 15")])
        static let cash = WebIcon(width: 2, [.line("M3 7L21 7L21 17L3 17ZM9.5 12C9.5 13.381 10.619 14.5 12 14.5C13.381 14.5 14.5 13.381 14.5 12C14.5 10.619 13.381 9.5 12 9.5C10.619 9.5 9.5 10.619 9.5 12M6.5 12L6.51 12M17.5 12L17.51 12")])
        static let tree = WebIcon(width: 2, [.line("M12 3L18 11L14.5 11L18.5 16.5L5.5 16.5L9.5 11L6 11ZM12 16.5L12 21")])
        static let wheelchair = WebIcon(width: 2, [.line("M8.4 4.5C8.4 5.384 9.116 6.1 10 6.1C10.884 6.1 11.6 5.384 11.6 4.5C11.6 3.616 10.884 2.9 10 2.9C9.116 2.9 8.4 3.616 8.4 4.5M10 8L10 14L15.5 14L18 19M10 10.8L14.5 10.8M7.3 12.2C5.104 12.846 3.627 14.902 3.715 17.19C3.804 19.478 5.435 21.413 7.675 21.888C9.915 22.363 12.191 21.255 13.2 19.2")])
        static let elevator = WebIcon(width: 2, [.line("M5 3.5L19 3.5L19 20.5L5 20.5ZM9 9L12 6L15 9M9 15L12 18L15 15")])
        static let tactile = WebIcon(width: 2, [.line("M4 4L20 4L20 20L4 20ZM9 9L9.01 9M15 9L15.01 9M9 15L9.01 15M15 15L15.01 15")])
        static let sound = WebIcon(width: 2, [.line("M4 9.5L7.5 9.5L12 5.5L12 18.5L7.5 14.5L4 14.5ZM15.5 9C16.361 9.759 16.854 10.852 16.854 12C16.854 13.148 16.361 14.241 15.5 15M18 6.5C19.531 7.919 20.401 9.912 20.401 12C20.401 14.088 19.531 16.081 18 17.5")])
        static let ticket = WebIcon(width: 2, [.line("M4 7L20 7L20 10.2C19.006 10.2 18.2 11.006 18.2 12C18.2 12.994 19.006 13.8 20 13.8L20 17L4 17L4 13.8C4.994 13.8 5.8 12.994 5.8 12C5.8 11.006 4.994 10.2 4 10.2ZM14.5 7L14.5 17")])
        static let bus = WebIcon(width: 2, [.line("M6.5 4L17.5 4C18.881 4 20 5.119 20 6.5L20 15.5C20 16.881 18.881 18 17.5 18L6.5 18C5.119 18 4 16.881 4 15.5L4 6.5C4 5.119 5.119 4 6.5 4ZM4 11L20 11M7.5 18L7.5 20.5M16.5 18L16.5 20.5")])
        static let train = WebIcon(width: 2, [.line("M8 3L16 3C17.657 3 19 4.343 19 6L19 14C19 15.657 17.657 17 16 17L8 17C6.343 17 5 15.657 5 14L5 6C5 4.343 6.343 3 8 3ZM5 10L19 10M8.5 21L10.5 17M15.5 21L13.5 17")])
        static let bike = WebIcon(width: 2, [.line("M2 16.5C2 18.433 3.567 20 5.5 20C7.433 20 9 18.433 9 16.5C9 14.567 7.433 13 5.5 13C3.567 13 2 14.567 2 16.5M15 16.5C15 18.433 16.567 20 18.5 20C20.433 20 22 18.433 22 16.5C22 14.567 20.433 13 18.5 13C16.567 13 15 14.567 15 16.5M5.5 16.5L9 9L15.5 9L18.5 16.5M12 16.5L9 9M7.5 6L10.5 6M15.5 9L14.5 6L16.5 6")])
        static let wrench = WebIcon(width: 2, [.line("M14.5 4C12.837 4.008 11.287 4.843 10.365 6.226C9.442 7.61 9.268 9.362 9.9 10.9L4 16.8L7.2 20L13.1 14.1C14.638 14.732 16.39 14.558 17.774 13.635C19.157 12.713 19.992 11.163 20 9.5L17 12.5L13.5 11.5L12.5 8L15.5 5C15.2 5 14.9 4.9 14.5 4.9Z")])
        static let car = WebIcon(width: 2, [.line("M5 16L5 12L7 7L17 7L19 12L19 16ZM3.5 16L20.5 16M7.5 16L7.5 18.5M16.5 16L16.5 18.5M7.5 12.5L7.51 12.5M16.5 12.5L16.51 12.5")])
        static let parking = WebIcon(width: 2, [.line("M5 3.5L19 3.5C19.828 3.5 20.5 4.172 20.5 5L20.5 19C20.5 19.828 19.828 20.5 19 20.5L5 20.5C4.172 20.5 3.5 19.828 3.5 19L3.5 5C3.5 4.172 4.172 3.5 5 3.5ZM9.5 17L9.5 7L13 7C14.657 7 16 8.343 16 10C16 11.657 14.657 13 13 13L9.5 13")])
        static let swing = WebIcon(width: 2, [.line("M3 20L7 4L17 4L21 20M9.5 4L9.5 13M14.5 4L14.5 13M8 13L11 13M13 13L16 13")])
        static let child = WebIcon(width: 2, [.line("M9.5 6C9.5 7.381 10.619 8.5 12 8.5C13.381 8.5 14.5 7.381 14.5 6C14.5 4.619 13.381 3.5 12 3.5C10.619 3.5 9.5 4.619 9.5 6M7 11L12 9.5L17 11M12 9.5L12 15M9 21L12 15L15 21")])
        static let school = WebIcon(width: 2, [.line("M2.5 9.5L12 5L21.5 9.5L12 14ZM6.5 11.5L6.5 16C9.5 18.5 14.5 18.5 17.5 16L17.5 11.5M21.5 9.5L21.5 14.5")])
        static let ball = WebIcon(width: 2, [.line("M12 3C7.029 3 3 7.029 3 12C3 16.971 7.029 21 12 21C16.971 21 21 16.971 21 12C21 7.029 16.971 3 12 3ZM12 8L15.8 10.8L14.3 15.3L9.7 15.3L8.2 10.8Z")])
        static let star = WebIcon(width: 2, [.line("M12 3.5L14.6 8.8L20.5 9.7L16.2 13.8L17.2 19.6L12 16.9L6.8 19.6L7.8 13.8L3.5 9.7L9.4 8.8Z")])
        static let swim = WebIcon(width: 2, [.line("M3 17C4.5 18.2 6 18.2 7.5 17C9 15.8 10.5 15.8 12 17C13.5 18.2 15 18.2 16.5 17C18 15.8 19.5 15.8 21 17M8 14L8 5.5C8 4.395 8.895 3.5 10 3.5C11.105 3.5 12 4.395 12 5.5M16 14L16 5.5C16 4.395 15.105 3.5 14 3.5M8 8.5L16 8.5M8 11.5L16 11.5")])
        static let bed = WebIcon(width: 2, [.line("M3 19L3 6M3 14L21 14L21 19M21 14L21 12.5C21 11.119 19.881 10 18.5 10L11 10L11 14M5.2 11.5C5.2 12.494 6.006 13.3 7 13.3C7.994 13.3 8.8 12.494 8.8 11.5C8.8 10.506 7.994 9.7 7 9.7C6.006 9.7 5.2 10.506 5.2 11.5")])
        static let worship = WebIcon(width: 2, [.line("M12 3L17 8L17 21M12 3L7 8L7 21M4 21L20 21M10.5 21L10.5 17C10.5 16.172 11.172 15.5 12 15.5C12.828 15.5 13.5 16.172 13.5 17L13.5 21M12 11L12.01 11")])
        static let bin = WebIcon(width: 2, [.line("M5 7L19 7M9 7L9 4.5L15 4.5L15 7M6.5 7L7.5 20.5L16.5 20.5L17.5 7M10 11L10 17M14 11L14 17")])
        static let plane = WebIcon(width: 2, [.line("M10.5 4.5C10.5 3.672 11.172 3 12 3C12.828 3 13.5 3.672 13.5 4.5L13.5 9L21 13.5L21 15.5L13.5 13L13.5 17.5L15.5 19L15.5 20.5L12 19.5L8.5 20.5L8.5 19L10.5 17.5L10.5 13L3 15.5L3 13.5L10.5 9Z")])
        static let castle = WebIcon(width: 2, [.line("M4 21L4 8L7 8L7 10.5L9 10.5L9 8L11 8L11 10.5L13 10.5L13 8L15 8L15 10.5L17 10.5L17 8L20 8L20 21ZM10 21L10 17.5C10 16.395 10.895 15.5 12 15.5C13.105 15.5 14 16.395 14 17.5L14 21")])
        static let scissors = WebIcon(width: 2, [.line("M3.5 6C3.5 7.381 4.619 8.5 6 8.5C7.381 8.5 8.5 7.381 8.5 6C8.5 4.619 7.381 3.5 6 3.5C4.619 3.5 3.5 4.619 3.5 6M3.5 18C3.5 19.381 4.619 20.5 6 20.5C7.381 20.5 8.5 19.381 8.5 18C8.5 16.619 7.381 15.5 6 15.5C4.619 15.5 3.5 16.619 3.5 18M8 7.5L20 18M8 16.5L20 6")])
        static let tent = WebIcon(width: 2, [.line("M2.5 20L21.5 20M12 4L3.5 20M12 4L20.5 20M12 13L9 20M12 13L15 20")])
        static let mask = WebIcon(width: 2, [.line("M4 5L20 5L20 12C20 16.418 16.418 20 12 20C7.582 20 4 16.418 4 12ZM8.5 10L8.51 10M15.5 10L15.51 10M9 14.5C9.759 15.361 10.852 15.854 12 15.854C13.148 15.854 14.241 15.361 15 14.5")])
        static let bread = WebIcon(width: 2, [.line("M5 11C5 8.515 8.134 6.5 12 6.5C15.866 6.5 19 8.515 19 11L19 19L5 19ZM9 9.5L9 12.5M12 9L12 12M15 9.5L15 12.5")])
        static let eye = WebIcon(width: 2, [.line("M2.5 12C2.5 12 6 5.5 12 5.5C18 5.5 21.5 12 21.5 12C21.5 12 18 18.5 12 18.5C6 18.5 2.5 12 2.5 12ZM9.5 12C9.5 13.381 10.619 14.5 12 14.5C13.381 14.5 14.5 13.381 14.5 12C14.5 10.619 13.381 9.5 12 9.5C10.619 9.5 9.5 10.619 9.5 12")])
        /// By the names the web's data has for them.
        static let named: [String: WebIcon] = ["calendar": calendar, "cross": cross, "wc": wc, "drop": drop, "hospital": hospital, "sign": sign, "bolt": bolt, "aed": aed, "tooth": tooth, "phone": phone, "shield": shield, "info": info, "people": people, "heart": heart, "mail": mail, "building": building, "briefcase": briefcase, "book": book, "glass": glass, "wifi": wifi, "brush": brush, "plug": plug, "lock": lock, "fork": fork, "icecream": icecream, "cup": cup, "bag": bag, "cart": cart, "bench": bench, "stall": stall, "shelter": shelter, "cash": cash, "tree": tree, "wheelchair": wheelchair, "elevator": elevator, "tactile": tactile, "sound": sound, "ticket": ticket, "bus": bus, "train": train, "bike": bike, "wrench": wrench, "car": car, "parking": parking, "swing": swing, "child": child, "school": school, "ball": ball, "star": star, "swim": swim, "bed": bed, "worship": worship, "bin": bin, "plane": plane, "castle": castle, "scissors": scissors, "tent": tent, "mask": mask, "bread": bread, "eye": eye]
    }

    /// src/app/journey-steps.ts: the steps of a followed journey
    enum Step {
        static let train = WebIcon(width: 2, [.line("M7 3L17 3C18.657 3 20 4.343 20 6L20 14C20 15.657 18.657 17 17 17L7 17C5.343 17 4 15.657 4 14L4 6C4 4.343 5.343 3 7 3ZM4 10L20 10M8 17L6 21M16 17L18 21M8.5 13.5L8.51 13.5M15.5 13.5L15.51 13.5")])
        static let tram = WebIcon(width: 2, [.line("M7 6L17 6C18.105 6 19 6.895 19 8L19 16C19 17.105 18.105 18 17 18L7 18C5.895 18 5 17.105 5 16L5 8C5 6.895 5.895 6 7 6ZM9 2.5L15 2.5M12 2.5L12 6M5 12L19 12M8 18L6 21M16 18L18 21")])
        static let bus = WebIcon(width: 2, [.line("M6 3L18 3C19.105 3 20 3.895 20 5L20 17L4 17L4 5C4 3.895 4.895 3 6 3ZM4 11L20 11M7 17L7 20M17 17L17 20")])
        static let boat = WebIcon(width: 2, [.line("M3 15L5 20L19 20L21 15ZM6 15L6 9L18 9L18 15M12 5L12 9")])
        static let cable = WebIcon(width: 2, [.line("M3 4L21 8M12 6L12 10M7 10L17 10L17 18L7 18ZM7 14L17 14")])
        static let walk = WebIcon(width: 2, [.line("M11.1 4.2C11.1 5.249 11.951 6.1 13 6.1C14.049 6.1 14.9 5.249 14.9 4.2C14.9 3.151 14.049 2.3 13 2.3C11.951 2.3 11.1 3.151 11.1 4.2Z"), .line("M10.5 21L12 15.5L14.5 18L14.5 21M8.5 12.5L11 8L14 9L16 12.5M12 15.5L10.8 9")])
        static let pin = WebIcon(width: 2, [.line("M12 21C12 21 5.5 15 5.5 10C5.5 6.41 8.41 3.5 12 3.5C15.59 3.5 18.5 6.41 18.5 10C18.5 15 12 21 12 21Z"), .line("M9.7 10C9.7 11.27 10.73 12.3 12 12.3C13.27 12.3 14.3 11.27 14.3 10C14.3 8.73 13.27 7.7 12 7.7C10.73 7.7 9.7 8.73 9.7 10Z")])
        static let change = WebIcon(width: 2, [.line("M4 8L18 8L14.5 4.5M20 16L6 16L9.5 19.5")])
        static let arrow = WebIcon(width: 2, [.line("M5 12L19 12M13 6L19 12L13 18")])
        static let up = WebIcon(width: 2, [.line("M12 19L12 5M6 11L12 5L18 11")])
        static let chevron = WebIcon(width: 2, [.line("M9 6L15 12L9 18")], isAlong: true)
        static let check = WebIcon(width: 2, [.line("M5 12.5L9.5 17L19 7.5")])
        static let left = WebIcon(width: 2, [.line("M9 14L4 9L9 4"), .line("M4 9L14 9C17.314 9 20 11.686 20 15L20 20")])
        static let right = WebIcon(width: 2, [.line("M15 14L20 9L15 4"), .line("M20 9L10 9C6.686 9 4 11.686 4 15L4 20")])
        static let straight = WebIcon(width: 2, [.line("M12 20L12 4M6 10L12 4L18 10")])
        static let stairs = WebIcon(width: 2, [.line("M4 20L9 20L9 15L14 15L14 10L19 10L19 5")])
    }

    /// src/station-view.ts: the station in 3D
    enum Station {
        static let close = WebIcon(width: 2, [.line("M6 6L18 18M18 6L6 18")])
        static let stairs = WebIcon(width: 2, [.line("M3 20L8 20L8 16L12 16L12 12L16 12L16 8L21 8")])
        static let ramp = WebIcon(width: 2, [.line("M3 19L21 19L3 11Z")])
        static let walk = WebIcon(width: 2, [.line("M11.2 4.5C11.2 5.494 12.006 6.3 13 6.3C13.994 6.3 14.8 5.494 14.8 4.5C14.8 3.506 13.994 2.7 13 2.7C12.006 2.7 11.2 3.506 11.2 4.5Z"), .line("M10 21L12.2 14.5L15 17L15 21M12.2 14.5L13 9L9.5 11L9.5 14M13 9L15.5 12L18 12")])
        static let escalator = WebIcon(width: 2, [.line("M3 19L7 19L17 7L21 7"), .line("M7 19L5.5 16M11 14L9.5 11M15 9.5L13.5 6.5")])
        static let elevator = WebIcon(width: 2, [.line("M7 3L17 3C18.105 3 19 3.895 19 5L19 19C19 20.105 18.105 21 17 21L7 21C5.895 21 5 20.105 5 19L5 5C5 3.895 5.895 3 7 3Z"), .line("M9.5 10L12 7L14.5 10M9.5 14L12 17L14.5 14")])
        static let arrive = WebIcon(width: 2, [.line("M6 21L6 4M6 4L17 4L14.5 8L17 12L6 12")])
        static let up = WebIcon(width: 2, [.line("M12 19L12 5M6 11L12 5L18 11")])
        static let down = WebIcon(width: 2, [.line("M12 5L12 19M6 13L12 19L18 13")])
        static let whole = WebIcon(width: 2, [.line("M4 9L4 4L9 4M20 9L20 4L15 4M4 15L4 20L9 20M20 15L20 20L15 20")])
        static let play = WebIcon(width: 2, [.both("M8 5.5L8 18.5L18.5 12Z")])
        static let pause = WebIcon(width: 2, [.line("M8 5L8 19M16 5L16 19")])
        static let eye = WebIcon(width: 2, [.line("M2 12C2 12 5.6 5 12 5C18.4 5 22 12 22 12C22 12 18.4 19 12 19C5.6 19 2 12 2 12Z"), .line("M9 12C9 13.657 10.343 15 12 15C13.657 15 15 13.657 15 12C15 10.343 13.657 9 12 9C10.343 9 9 10.343 9 12Z")])
        static let list = WebIcon(width: 2, [.line("M9 6L20 6M9 12L20 12M9 18L20 18M4.5 6L4.51 6M4.5 12L4.51 12M4.5 18L4.51 18")])
        static let alert = WebIcon(width: 2, [.line("M12 3L21.5 20L2.5 20Z"), .line("M12 10L12 14.5M12 17.5L12.01 17.5")])
        static let me = WebIcon(width: 2, [.line("M8.5 12C8.5 13.933 10.067 15.5 12 15.5C13.933 15.5 15.5 13.933 15.5 12C15.5 10.067 13.933 8.5 12 8.5C10.067 8.5 8.5 10.067 8.5 12Z"), .line("M12 2L12 5M12 19L12 22M2 12L5 12M19 12L22 12"), .line("M4.5 12C4.5 16.142 7.858 19.5 12 19.5C16.142 19.5 19.5 16.142 19.5 12C19.5 7.858 16.142 4.5 12 4.5C7.858 4.5 4.5 7.858 4.5 12Z")])
        static let train = WebIcon(width: 2, [.line("M8 3L16 3C17.657 3 19 4.343 19 6L19 14C19 15.657 17.657 17 16 17L8 17C6.343 17 5 15.657 5 14L5 6C5 4.343 6.343 3 8 3Z"), .line("M5 11L19 11M9 21L7 17M15 21L17 17"), .line("M9 14L9.01 14M15 14L15.01 14")])
        static let wheelchair = WebIcon(width: 2, [.line("M9.4 4C9.4 4.884 10.116 5.6 11 5.6C11.884 5.6 12.6 4.884 12.6 4C12.6 3.116 11.884 2.4 11 2.4C10.116 2.4 9.4 3.116 9.4 4Z"), .line("M11 7L11 13L16 13L18 18"), .line("M8 10.5C5.651 11.523 4.32 14.033 4.79 16.551C5.26 19.07 7.407 20.93 9.966 21.037C12.526 21.145 14.821 19.47 15.5 17")])
        static let bike = WebIcon(width: 2, [.line("M2.5 16C2.5 17.933 4.067 19.5 6 19.5C7.933 19.5 9.5 17.933 9.5 16C9.5 14.067 7.933 12.5 6 12.5C4.067 12.5 2.5 14.067 2.5 16Z"), .line("M14.5 16C14.5 17.933 16.067 19.5 18 19.5C19.933 19.5 21.5 17.933 21.5 16C21.5 14.067 19.933 12.5 18 12.5C16.067 12.5 14.5 14.067 14.5 16Z"), .line("M6 16L10 9L15 9L18 16M10 9L13 16L6 16")])
        static let family = WebIcon(width: 2, [.line("M6 5C6 6.105 6.895 7 8 7C9.105 7 10 6.105 10 5C10 3.895 9.105 3 8 3C6.895 3 6 3.895 6 5Z"), .line("M14.9 9C14.9 9.884 15.616 10.6 16.5 10.6C17.384 10.6 18.1 9.884 18.1 9C18.1 8.116 17.384 7.4 16.5 7.4C15.616 7.4 14.9 8.116 14.9 9Z"), .line("M8 8L8 21M5 12L11 12M16.5 12L16.5 21")])
        static let food = WebIcon(width: 2, [.line("M7 3L7 11M5 3L5 8C5 9.105 5.895 10 7 10C8.105 10 9 9.105 9 8L9 3M7 11L7 21M16 3C14 4 13 7 13 10L16 10L16 21")])
        static let tram = WebIcon(width: 2, [.line("M8.5 5L15.5 5C16.881 5 18 6.119 18 7.5L18 15.5C18 16.881 16.881 18 15.5 18L8.5 18C7.119 18 6 16.881 6 15.5L6 7.5C6 6.119 7.119 5 8.5 5Z"), .line("M6 12L18 12M9 2L15 2M12 2L12 5M9 21L10.5 18M15 21L13.5 18")])
        static let bus = WebIcon(width: 2, [.line("M6.5 4L17.5 4C18.881 4 20 5.119 20 6.5L20 14.5C20 15.881 18.881 17 17.5 17L6.5 17C5.119 17 4 15.881 4 14.5L4 6.5C4 5.119 5.119 4 6.5 4Z"), .line("M4 11L20 11M7 20L7 17M17 20L17 17M8 14L8.01 14M16 14L16.01 14")])
    }

    /// src/onboarding.ts, onboarding.css: the demo's signs, its button to go faster, the tick of a choice
    enum Tour {
        static let walk = WebIcon(width: 2, [.fill("M10.7 4.6C10.7 5.594 11.506 6.4 12.5 6.4C13.494 6.4 14.3 5.594 14.3 4.6C14.3 3.606 13.494 2.8 12.5 2.8C11.506 2.8 10.7 3.606 10.7 4.6Z"), .line("M12.5 8.2L9.9 13.2L13 15.8L13.6 20.8M9.9 13.2L8.7 16.8L6.3 19.8M12.5 8.2L15.7 10.8L18.5 11.4M12.3 8.4L8.7 9.8L7.8 12.8")])
        static let tram = WebIcon(width: 2, [.line("M8.5 5L15.5 5C17.157 5 18.5 6.343 18.5 8L18.5 14.5C18.5 16.157 17.157 17.5 15.5 17.5L8.5 17.5C6.843 17.5 5.5 16.157 5.5 14.5L5.5 8C5.5 6.343 6.843 5 8.5 5Z"), .line("M5.5 11.5L18.5 11.5M9 20.5L10.5 17.5M15 20.5L13.5 17.5M9 5L12 2.5L15 5"), .fill("M8.1 14.5C8.1 14.997 8.503 15.4 9 15.4C9.497 15.4 9.9 14.997 9.9 14.5C9.9 14.003 9.497 13.6 9 13.6C8.503 13.6 8.1 14.003 8.1 14.5Z"), .fill("M14.1 14.5C14.1 14.997 14.503 15.4 15 15.4C15.497 15.4 15.9 14.997 15.9 14.5C15.9 14.003 15.497 13.6 15 13.6C14.503 13.6 14.1 14.003 14.1 14.5Z")])
        static let wait = WebIcon(width: 2, [.line("M3.5 12C3.5 16.694 7.306 20.5 12 20.5C16.694 20.5 20.5 16.694 20.5 12C20.5 7.306 16.694 3.5 12 3.5C7.306 3.5 3.5 7.306 3.5 12Z"), .line("M12 7.5L12 12L15 14")])
        static let off = WebIcon(width: 2, [.line("M12 21C12 21 5.5 15.4 5.5 10.5C5.5 6.91 8.41 4 12 4C15.59 4 18.5 6.91 18.5 10.5C18.5 15.4 12 21 12 21Z"), .line("M9.6 10.5C9.6 11.825 10.675 12.9 12 12.9C13.325 12.9 14.4 11.825 14.4 10.5C14.4 9.175 13.325 8.1 12 8.1C10.675 8.1 9.6 9.175 9.6 10.5Z")])
        static let fast = WebIcon(width: 2, [.fill("M4 6.5L11 12L4 17.5ZM13 6.5L20 12L13 17.5Z")])
        static let tick = WebIcon(box: CGRect(x: 0, y: 0, width: 14, height: 14), width: 2.4, [.line("M2.5 7.5L5.5 10.5L11.5 3.5")])
    }

    /// src/onboarding.ts ART: the drawing of the first page, by its classes
    enum TourArt {
        static let block = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M0 0L118 0L104 52L0 52ZM150 0L340 0L340 38L140 38ZM0 118L62 118L42 190L0 190ZM214 142L340 142L340 190L200 190Z")])
        static let mon = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M101 76L109 76C111.761 76 114 78.239 114 81L114 89C114 91.761 111.761 94 109 94L101 94C98.239 94 96 91.761 96 89L96 81C96 78.239 98.239 76 101 76Z")])
        static let `case` = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M62 150C84 112 118 108 150 118C182 128 212 122 234 96C256 70 260 56 280 48")])
        static let way = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M62 150C84 112 118 108 150 118M234 96C256 70 260 56 280 48")])
        static let tram = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M150 118C182 128 212 122 234 96")])
        static let chev = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M100 124L108 119L106 128")])
        static let stop = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M143.5 118C143.5 121.59 146.41 124.5 150 124.5C153.59 124.5 156.5 121.59 156.5 118C156.5 114.41 153.59 111.5 150 111.5C146.41 111.5 143.5 114.41 143.5 118Z"), .line("M227.5 96C227.5 99.59 230.41 102.5 234 102.5C237.59 102.5 240.5 99.59 240.5 96C240.5 92.41 237.59 89.5 234 89.5C230.41 89.5 227.5 92.41 227.5 96Z")])
        static let you = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M62 136L73 162L62 156L51 162Z")])
        static let pin = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M271 48C271 52.971 275.029 57 280 57C284.971 57 289 52.971 289 48C289 43.029 284.971 39 280 39C275.029 39 271 43.029 271 48Z")])
        static let bay = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M143 134L155 134C158.866 134 162 137.134 162 141L162 153C162 156.866 158.866 160 155 160L143 160C139.134 160 136 156.866 136 153L136 141C136 137.134 139.134 134 143 134Z")])
        static let line = WebIcon(box: CGRect(x: 0, y: 0, width: 340, height: 190), width: 1, [.line("M191 92L203 92C206.866 92 210 95.134 210 99L210 107C210 110.866 206.866 114 203 114L191 114C187.134 114 184 110.866 184 107L184 99C184 95.134 187.134 92 191 92Z")])
    }

    /// src/onboarding.ts: what makes a way hard, with the colour of its tile
    enum Need {
        static let wheelchair = WebIcon(width: 2.1, [.fill("M8.3 4.5C8.3 5.439 9.061 6.2 10 6.2C10.939 6.2 11.7 5.439 11.7 4.5C11.7 3.561 10.939 2.8 10 2.8C9.061 2.8 8.3 3.561 8.3 4.5Z"), .line("M10 8L10 14L15.5 14L18 19M10 10.8L14.5 10.8M7.3 12.2C5.104 12.846 3.627 14.902 3.715 17.19C3.804 19.478 5.435 21.413 7.675 21.888C9.915 22.363 12.191 21.255 13.2 19.2")], tile: Palette.navy)
        static let stepFree = WebIcon(width: 2.1, [.line("M3 18.5L21 18.5L21 9.5Z")], tile: Palette.sun, ink: Color(hex: 0x344D77))
        static let fewerStairs = WebIcon(width: 2.1, [.line("M4 20L9 20L9 15L14 15L14 10L19 10L19 5")], tile: Palette.tang)
        static let noEscalators = WebIcon(width: 2.1, [.line("M3 15.5L7.5 15.5L15 7L21 7M3 20L9.5 20L17 11.5L21 11.5")], tile: Palette.rose)
        static let lowVision = WebIcon(width: 2.1, [.line("M2.5 12C2.5 12 6 5.5 12 5.5C18 5.5 21.5 12 21.5 12C21.5 12 18 18.5 12 18.5C6 18.5 2.5 12 2.5 12Z"), .line("M9 12C9 13.657 10.343 15 12 15C13.657 15 15 13.657 15 12C15 10.343 13.657 9 12 9C10.343 9 9 10.343 9 12Z")], tile: Palette.rose)
    }
}
