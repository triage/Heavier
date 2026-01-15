//
//  PickerTransparent.swift
//  Overload
//
//  Created by Eric Schulte on 10/29/20.
//

import Foundation
import SwiftUI

extension UIPickerView {
   open override var intrinsicContentSize: CGSize {
       CGSize(
        width: UIView.noIntrinsicMetric,
        height: TransparentPickerView.height
       )
   }
}

final class TransparentPickerView: UIPickerView {
    static let height: CGFloat = 85
    override func layoutSubviews() {
        super.layoutSubviews()
        subviews[1].isHidden = true
    }
}

/**
 iOS Picker class with the update bug which can cause the SwiftUI picker to reset.
 */
struct TransparentPicker<Content: View>: UIViewRepresentable {
    class Coordinator: NSObject, UIPickerViewDataSource, UIPickerViewDelegate, UIGestureRecognizerDelegate {
        @Binding var selection: Int
        
        var initialSelection: Int?
        var viewForRow: (Int) -> Content
        var rowCount: Int
        var onTap: (() -> Void)?
        private let rowHeight: CGFloat = 50.0

        func numberOfComponents(in pickerView: UIPickerView) -> Int {
            1
        }
        
        func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int {
            rowCount
        }
        
        func pickerView(_ pickerView: UIPickerView, rowHeightForComponent component: Int) -> CGFloat {
            return rowHeight
        }
        
        func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
            self.selection = row
        }
        
        func pickerView(
            _ pickerView: UIPickerView,
            viewForRow row: Int,
            forComponent component: Int, reusing view: UIView?) -> UIView {
            
            let hostingController = UIHostingController(rootView: viewForRow(row))
            return hostingController.view
        }
        
        @objc func handleTap() {
            onTap?()
        }
        
        // Allow simultaneous gesture recognition
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return true
        }
        
        init(selection: Binding<Int>, viewForRow: @escaping (Int) -> Content, rowCount: Int, onTap: (() -> Void)? = nil) {
            self.viewForRow = viewForRow
            self._selection = selection
            self.rowCount = rowCount
            self.onTap = onTap
        }
    }
    
    @Binding var selection: Int
    
    var rowCount: Int
    let viewForRow: (Int) -> Content
    var onTap: (() -> Void)?

    func makeCoordinator() -> TransparentPicker.Coordinator {
        return Coordinator(selection: $selection, viewForRow: viewForRow, rowCount: rowCount, onTap: onTap)
    }

    func makeUIView(context: UIViewRepresentableContext<TransparentPicker>) -> TransparentPickerView {
        let view = TransparentPickerView()
        view.delegate = context.coordinator
        view.dataSource = context.coordinator
        view.clipsToBounds = true
        view.isUserInteractionEnabled = true
        
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap))
        tapGesture.cancelsTouchesInView = false
        tapGesture.delaysTouchesBegan = false
        tapGesture.delaysTouchesEnded = false
        tapGesture.delegate = context.coordinator
        view.addGestureRecognizer(tapGesture)
        
        return view
    }
    
    func updateUIView(_ uiView: TransparentPickerView, context: UIViewRepresentableContext<TransparentPicker>) {
        
        context.coordinator.viewForRow = self.viewForRow
        context.coordinator.rowCount = rowCount
        context.coordinator.onTap = onTap
        uiView.selectRow(selection, inComponent: 0, animated: true)
    }
}

struct TransparentPicker_Previews: PreviewProvider {
    @State static var selection = 0
    static var previews: some View {
        TransparentPicker(selection: $selection, rowCount: 20) { (row) in
            Text("Row-\(row)")
        }.frame(width: 200, height: 60.0, alignment: .center)
    }
}
