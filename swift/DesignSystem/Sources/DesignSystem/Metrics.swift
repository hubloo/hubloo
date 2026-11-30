import CoreGraphics

/// The spacings of the app: the only paddings and gaps a view uses.
public enum Spacing {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 6
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
}

/// The corner radii of the app.
public enum Radius {
    /// Rows, chips and menus items.
    public static let small: CGFloat = 8
    /// Cards.
    public static let card: CGFloat = 14
    /// Pills and the composer.
    public static let pill: CGFloat = 20
}
