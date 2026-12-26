import SwiftUI
import UIKit

/// A picture that can be pinched, moved, and double tapped to look closer. UIKit's scroll view does all of it.
struct ZoomView: UIViewRepresentable {
    let image: CGImage
    /// Another photo starts unzoomed. A better picture of the same one keeps its place.
    let photo: URL

    func makeUIView(context: Context) -> ZoomUIView { ZoomUIView() }
    func updateUIView(_ view: ZoomUIView, context: Context) { view.show(image, of: photo) }
}

final class ZoomUIView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private var photo: URL?

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ image: CGImage, of photo: URL) {
        if photo != self.photo {
            self.photo = photo
            setZoomScale(1, animated: false)
        }
        if picture.image?.cgImage !== image { picture.image = UIImage(cgImage: image) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoomScale == 1, picture.frame.size != bounds.size else { return }
        picture.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        guard zoomScale == 1 else { return setZoomScale(1, animated: true) }
        let centre = recognizer.location(in: picture), scale = 3.0
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height),
             animated: true)
    }
}
