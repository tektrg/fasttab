import SwiftUI

/// Single-question header shared by `AnswerCardView` and `PanePeekView`.
struct QuestionHeadingView: View {
    let title: String
    let question: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !title.isEmpty {
                Text(title.uppercased())
                    .font(.avenir(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(question)
                .font(.avenir(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Multi-question form header ("1 of N · HEADER") shared by `AnswerFormView` and `PanePeekView`.
struct FormQuestionHeadingView<Trailing: View>: View {
    let index: Int
    let total: Int
    let question: FormQuestion
    @ViewBuilder let trailing: () -> Trailing

    init(
        index: Int,
        total: Int,
        question: FormQuestion,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.index = index
        self.total = total
        self.question = question
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("\(index + 1) of \(total)\(question.header.isEmpty ? "" : " · " + question.header.uppercased())")
                    .font(.avenir(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                trailing()
            }
            Text(QuestionDisplayText.clean(question.question))
                .font(.avenir(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
