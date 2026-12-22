import Markdown

/// How the converter's rewriters build a changed node.
///
/// In swift-markdown, changing a node that is still attached to its parent --
/// `withUncheckedChildren`, or setting a property such as `destination` --
/// also makes a new copy of that parent and of every ancestor up to the root,
/// each with its whole list of children. A rewriter throws those copies away,
/// because every parent is rebuilt from its children's results anyway, and
/// making them once per node takes time proportional to the square of the
/// number of siblings. A node detached first is changed on its own.
///
/// So: no rewriter here changes a node it was handed without going through one
/// of these, and none relies on `MarkupRewriter`'s own `defaultVisit`.
extension Markup {
    /// This node on its own, to be changed: the same content, no parent.
    var detached: Self { (detachedFromParent as? Self) ?? self }

    /// This node with `children` in place of its own, and no parent.
    func rebuilt(with children: [Markup]) -> Markup {
        detachedFromParent.withUncheckedChildren(children)
    }
}

extension MarkupRewriter {
    /// What `MarkupRewriter.defaultVisit` does, without the copying: the node
    /// rebuilt from its visited children, those visited to nil left out.
    mutating func rebuildingVisit(_ markup: Markup) -> Markup {
        var children: [Markup] = []
        children.reserveCapacity(markup.childCount)
        for child in markup.children {
            if let rewritten = visit(child) { children.append(rewritten) }
        }
        return markup.rebuilt(with: children)
    }
}
