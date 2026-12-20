import BarKitPreviewRender
import Foundation
import RipcordUI

// Renders the menu to PNG files. Usage: swift run RenderPreviews <output-directory>
let out = CommandLine.arguments.dropFirst().first ?? "build/previews"
PreviewRenderer.prepareForCommandLineUse()
try PreviewRenderer.renderAll(RipcordPreviewState.self, to: out) { state in
    MenuContentView(model: .preview(state), settingsInitiallyExpanded: state.showsSettings)
}
