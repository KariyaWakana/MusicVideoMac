import SwiftUI

struct ImageCropperView: View {
    @Bindable var viewModel: AppViewModel
    private let origin: UUID
    @Environment(\.dismiss) var dismiss
    @Environment(\.undoManager) var undoManager

    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero

    // Gestures state
    @GestureState private var magnifyBy: CGFloat = 1.0
    @GestureState private var dragOffset: CGSize = .zero

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        origin = viewModel.sessionID
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Adjust Cover Crop")
                .font(.headline)
                .padding()

            Text("Pinch to zoom or use the slider. Drag to reposition, or use the arrow buttons for precise adjustments.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 10)

            if let image = viewModel.imageToCrop {
                GeometryReader { geometry in
                    let size = min(geometry.size.width, geometry.size.height)
                    let displayScale = calculateInitialScale(imageSize: image.size, frameSize: size)

                    ZStack {
                        // Checkerboard background for transparency
                        Color.black.opacity(0.1)

                        // The Image
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: image.size.width * displayScale, height: image.size.height * displayScale)
                            .scaleEffect(scale * magnifyBy)
                            .offset(x: offset.width + dragOffset.width, y: offset.height + dragOffset.height)
                            .gesture(
                                DragGesture()
                                    .updating($dragOffset) { value, state, _ in
                                        state = value.translation
                                    }
                                    .onEnded { value in
                                        offset.width += value.translation.width
                                        offset.height += value.translation.height
                                    }
                            )
                            .gesture(
                                MagnificationGesture()
                                    .updating($magnifyBy) { value, state, _ in
                                        state = value
                                    }
                                    .onEnded { value in
                                        scale *= value
                                        // Prevent zooming out too much
                                        if scale < 0.5 { scale = 0.5 }
                                    }
                            )

                        // The Cropping Mask (Square)
                        Rectangle()
                            .fill(Color.black.opacity(0.6))
                            .reverseMask {
                                Rectangle()
                                    .frame(width: size, height: size)
                            }
                            .allowsHitTesting(false)

                        // Crop Border
                        Rectangle()
                            .stroke(Color.white, lineWidth: 2)
                            .frame(width: size, height: size)
                            .allowsHitTesting(false)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .frame(width: 400, height: 400) // Fixed UI size for the cropper
                .background(Color(NSColor.windowBackgroundColor))
            } else {
                Text("No image selected")
                    .frame(width: 400, height: 400)
            }

            if viewModel.imageToCrop != nil {
                VStack(spacing: 10) {
                    HStack {
                        Label("Zoom", systemImage: "plus.magnifyingglass")
                            .frame(width: 80, alignment: .leading)
                        Slider(value: $scale, in: 0.5...4.0, step: 0.05)
                            .accessibilityValue(Text("\(Int(scale * 100)) percent"))
                        Text("\(Int(scale * 100))%")
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                        Button("Reset") {
                            resetCropTransform()
                        }
                    }

                    HStack {
                        Text("Position")
                            .frame(width: 80, alignment: .leading)
                        Spacer()
                        ControlGroup {
                            Button {
                                offset.width -= 8
                            } label: {
                                Image(systemName: "arrow.left")
                            }
                            .accessibilityLabel("Move Image Left")

                            Button {
                                offset.height -= 8
                            } label: {
                                Image(systemName: "arrow.up")
                            }
                            .accessibilityLabel("Move Image Up")

                            Button {
                                offset.height += 8
                            } label: {
                                Image(systemName: "arrow.down")
                            }
                            .accessibilityLabel("Move Image Down")

                            Button {
                                offset.width += 8
                            } label: {
                                Image(systemName: "arrow.right")
                            }
                            .accessibilityLabel("Move Image Right")
                        }
                        .controlSize(.small)
                        Spacer()
                    }
                }
                .padding(.horizontal, 50)
                .padding(.vertical, 10)
            }

            Divider()

            HStack {
                Button("Cancel") {
                    if viewModel.sessionID == origin { viewModel.imageToCrop = nil }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Apply Crop") {
                    if let img = viewModel.imageToCrop {
                        applyCrop(to: img)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .appPrimaryActionStyle()
            }
            .padding()
        }
        .frame(minWidth: 500, idealWidth: 500, minHeight: 650, idealHeight: 650)
    }

    private func calculateInitialScale(imageSize: NSSize, frameSize: CGFloat) -> CGFloat {
        // We want the shortest side of the image to perfectly fill the frame (aspectFill)
        let scaleX = frameSize / imageSize.width
        let scaleY = frameSize / imageSize.height
        return max(scaleX, scaleY)
    }

    private func resetCropTransform() {
        scale = 1.0
        offset = .zero
    }

    private func applyCrop(to originalImage: NSImage) {
        guard viewModel.sessionID == origin else { return }
        let newImage: NSImage
        do { newImage = try CoverCropper.crop(originalImage, scale: scale, offset: offset) }
        catch { viewModel.statusMessage = error.localizedDescription; return }

        let oldCover = viewModel.coverImage
        viewModel.coverImage = newImage
        viewModel.registerPropertyUndo(undoManager: undoManager, keyPath: \.coverImage, oldValue: oldCover, newValue: newImage)

        viewModel.imageToCrop = nil
        dismiss()
    }
}

// Helper for masking out the center
extension View {
    func reverseMask<Mask: View>(
        alignment: Alignment = .center,
        @ViewBuilder _ mask: () -> Mask
    ) -> some View {
        self.mask(
            ZStack {
                Rectangle()
                mask()
                    .blendMode(.destinationOut)
            }
        )
    }
}
