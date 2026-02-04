//
//  WorkoutSummaryView.swift
//  Heavier
//
//  Created by Claude on 2026-01-30.
//

import SwiftUI
import MarkdownUI
import ConfettiSwiftUI

public struct WorkoutSummaryView: View {
    @StateObject private var summaryService: WorkoutSummaryService
    @Environment(\.dismiss) private var dismiss

    private let targetDate: Date

    public init(date: Date? = nil) {
        let resolvedDate = date ?? Date()
        self.targetDate = resolvedDate
        _summaryService = StateObject(wrappedValue: WorkoutSummaryService(date: date))
    }

    public var body: some View {
        NavigationView {
            content
                .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            await summaryService.fetchSummary()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch summaryService.state {
        case .idle, .loading:
            loadingView
        case .ready:
            if let summary = summaryService.summary {
                WorkoutSummaryViewContent(date: targetDate, summary: summary, onSettingsChanged: {
                    // Clear cache and refetch summary
                    WorkoutSummaryService.clearCache(for: targetDate)
                    Task {
                        await summaryService.fetchSummary()
                    }
                })
            } else {
                errorView("No summary available")
            }
        case .error(let message):
            errorView(message)
        }
    }

    private var loadingView: some View {
        VStack(spacing: Theme.Spacing.large) {
            ProgressView()
                .scaleEffect(1.5)
                .padding(.bottom, Theme.Spacing.medium)

            Text("Your AI coach is reviewing your workout...")
                .sfCompactDisplay(.medium, size: 16)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: Theme.Spacing.large) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)

            Text(message)
                .sfCompactDisplay(.medium, size: 16)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.edgesDefault)

            Button(action: {
                Task {
                    await summaryService.fetchSummary()
                }
            }) {
                Text("Try Again")
                    .sfCompactDisplay(.medium, size: 16)
                    .padding(.horizontal, Theme.Spacing.large)
                    .padding(.vertical, Theme.Spacing.medium)
                    .background(Color(.accent))
                    .foregroundColor(.white)
                    .cornerRadius(Theme.Spacing.medium)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

public struct WorkoutSummaryViewContent: View {
    public let date: Date
    public let summary: String

    /// Callback invoked when settings change and cache should be invalidated
    public var onSettingsChanged: (() -> Void)?

    @State private var confettiCounter: Int = 0
    @State private var showSettings = false
    @State private var initialGoal: Settings.Goal?
    @State private var initialUserNotes: String?

    public init(date: Date, summary: String, onSettingsChanged: (() -> Void)? = nil) {
        self.date = date
        self.summary = summary
        self.onSettingsChanged = onSettingsChanged
    }
    
    enum Confetti {
        static let radius = 400.0
        static let duration = 2.0
    }
    
    func startConfetti() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        
        confettiCounter = 300
        withAnimation(.easeOut(duration: Confetti.duration)) {
            confettiCounter = 0
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            // Date header
            Text(date, format: .dateTime.month(.wide).day().year())
                .sfDisplay(.bold, size: Theme.Font.Size.large)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal)
                .padding(.top)

            ScrollView {
                Markdown(summary)
                    .padding(.horizontal)
                    .markdownTextStyle(\.emphasis) {
                        FontFamilyVariant(.normal)
                        FontWeight(.bold)
                        BackgroundColor(Color(.textInverseBackground))
                        ForegroundColor(Color(.textInverse))
                    }
                    .markdownTextStyle(\.strong) {
                        FontFamilyVariant(.normal)
                        FontWeight(.bold)
                        BackgroundColor(Color(.textInverseBackground))
                        ForegroundColor(Color(.textInverse))
                    }
            }

            // Improve Analysis button
            Button(action: {
                initialGoal = Settings.shared.goal
                initialUserNotes = Settings.shared.userNotes
                showSettings = true
            }) {
                HStack {
                    Image(systemName: "wand.and.sparkles")
                    Text("Improve Analysis", comment: "Button to open settings to improve analysis")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.medium)
                .background(Color(.systemGray6))
                .foregroundColor(.primary)
                .cornerRadius(Theme.Spacing.medium)
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .confettiCannon(
            counter: $confettiCounter,
            num: 50,
            rainHeight: 600,
            openingAngle: .degrees(0),
            closingAngle: .degrees(180),
            radius: Confetti.radius
        )
        .onAppear {
            startConfetti()
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            // Check if goal or userNotes changed
            let goalChanged = initialGoal != Settings.shared.goal
            let notesChanged = initialUserNotes != Settings.shared.userNotes

            if goalChanged || notesChanged {
                onSettingsChanged?()
            }
        }) {
            SettingsView()
        }
    }
}

// MARK: - Previews
struct WorkoutSummaryView_Previews: PreviewProvider {
    static let sampleSummaryEnglish = """
    *Solid lower body session today!* You hit three glute-focused exercises and showed some real strength progression.
    
    *New PR on hip thrusts!* You crushed *3 sets of 8 reps at 325 lbs* — that's a 5 lb jump from your previous best of 320 lbs (16 days ago). That warmup set at 270 for 14 reps was smart programming too. Your cable step-ups also progressed nicely: you worked up to *3 sets of 12 at 55 lbs*, which matches your previous best weight from 8 days ago but with better volume.
    
    For glute kickbacks, you hit *50 and 55 lbs for 12 reps* - matching your best weight     from your last session.
    
    You're building great consistency on these glute-dominant movements, which aligns perfectly with your hourglass shape goals. The hip thrust progression is especially impressive - you're steadily moving serious weight while maintaining good rep ranges.

    *Tip for next time:* Consider adding one more set to your glute kickbacks or trying to push for 13-14 reps at 55 lbs to keep that progressive overload going. You're building real strength here - keep showing up and the results will follow!
    """

    static let sampleSummaryRomanian = """
    *Sesiune solidă pentru partea inferioară a corpului astăzi!* Ai realizat trei exerciții axate pe fesieri și ai arătat o progresie reală a forței.
    
    *Record personal nou la hip thrusts!* Ai zdrobit *3 seturi de 8 repetiții la 147 kg* — aceasta este o creștere de 2 kg față de recordul tău anterior de 145 kg (acum 16 zile). Setul de încălzire la 122 kg pentru 14 repetiții a fost, de asemenea, o programare inteligentă. Cable step-ups au progresat frumos: ai ajuns la *3 seturi de 12 la 25 kg*, ceea ce egalează greutatea ta cea mai bună de acum 8 zile, dar cu volum mai bun.
    
    La glute kickbacks, ai realizat *23 și 25 kg pentru 12 repetiții* - egalând greutatea ta cea mai bună de la ultima sesiune.
    
    Construiești o consistență excelentă în aceste mișcări dominate de fesieri, ceea ce se aliniază perfect cu obiectivele tale de siluetă în formă de clepsidră. Progresia la hip thrust este deosebit de impresionantă - muți constant greutăți serioase menținând intervale bune de repetiții.

    *Sfat pentru data viitoare:* Consideră adăugarea unui set în plus la glute kickbacks sau încearcă să ajungi la 13-14 repetiții la 25 kg pentru a menține supraîncărcarea progresivă. Construiești forță reală aici - continuă să te prezinți și rezultatele vor urma!
    """

    static let sampleSummarySpanish = """
    *¡Sólida sesión de tren inferior hoy!* Realizaste tres ejercicios centrados en glúteos y mostraste una progresión real de fuerza.
    
    *¡Nuevo récord personal en hip thrusts!* Aplastaste *3 series de 8 repeticiones con 147 kg* — eso es un salto de 2 kg desde tu mejor marca anterior de 145 kg (hace 16 días). Ese set de calentamiento a 122 kg durante 14 repeticiones también fue una programación inteligente. Tus cable step-ups también progresaron bien: llegaste a *3 series de 12 con 25 kg*, lo que iguala tu mejor peso de hace 8 días pero con mejor volumen.
    
    En glute kickbacks, alcanzaste *23 y 25 kg durante 12 repeticiones* - igualando tu mejor peso de tu última sesión.
    
    Estás construyendo una gran consistencia en estos movimientos dominantes de glúteos, lo que se alinea perfectamente con tus objetivos de figura de reloj de arena. La progresión en hip thrust es especialmente impresionante - estás moviendo constantemente peso serio mientras mantienes buenos rangos de repeticiones.

    *Consejo para la próxima vez:* Considera agregar una serie más a tus glute kickbacks o intentar llegar a 13-14 repeticiones con 25 kg para mantener esa sobrecarga progresiva. Estás construyendo fuerza real aquí - ¡sigue presentándote y los resultados seguirán!
    """

    static let sampleSummaryFrench = """
    *Excellente séance pour le bas du corps aujourd'hui !* Vous avez réalisé trois exercices axés sur les fessiers et avez montré une vraie progression en force.
    
    *Nouveau record personnel aux hip thrusts !* Vous avez écrasé *3 séries de 8 répétitions à 147 kg* — c'est un bond de 2 kg par rapport à votre meilleur précédent de 145 kg (il y a 16 jours). Cette série d'échauffement à 122 kg pour 14 répétitions était également une programmation intelligente. Vos cable step-ups ont aussi bien progressé : vous êtes arrivé à *3 séries de 12 à 25 kg*, ce qui égale votre meilleur poids d'il y a 8 jours mais avec un meilleur volume.
    
    Pour les glute kickbacks, vous avez atteint *23 et 25 kg pour 12 répétitions* - égalant votre meilleur poids de votre dernière séance.
    
    Vous développez une excellente régularité sur ces mouvements dominés par les fessiers, ce qui s'aligne parfaitement avec vos objectifs de silhouette en sablier. La progression aux hip thrusts est particulièrement impressionnante - vous déplacez régulièrement un poids sérieux tout en maintenant de bonnes plages de répétitions.

    *Conseil pour la prochaine fois :* Envisagez d'ajouter une série supplémentaire à vos glute kickbacks ou essayez d'atteindre 13-14 répétitions à 25 kg pour maintenir cette surcharge progressive. Vous construisez une vraie force ici - continuez à vous présenter et les résultats suivront !
    """

    static let sampleSummaryItalian = """
    *Ottima sessione per la parte inferiore del corpo oggi!* Hai eseguito tre esercizi focalizzati sui glutei e hai mostrato una vera progressione di forza.
    
    *Nuovo record personale negli hip thrusts!* Hai dominato *3 serie di 8 ripetizioni a 147 kg* — questo è un salto di 2 kg rispetto al tuo miglior precedente di 145 kg (16 giorni fa). Anche quella serie di riscaldamento a 122 kg per 14 ripetizioni è stata una programmazione intelligente. I tuoi cable step-ups sono progrediti bene: sei arrivato a *3 serie di 12 a 25 kg*, che eguaglia il tuo miglior peso di 8 giorni fa ma con volume migliore.
    
    Per i glute kickbacks, hai raggiunto *23 e 25 kg per 12 ripetizioni* - eguagliando il tuo miglior peso della tua ultima sessione.
    
    Stai costruendo una grande costanza in questi movimenti dominati dai glutei, che si allinea perfettamente con i tuoi obiettivi di forma a clessidra. La progressione negli hip thrust è particolarmente impressionante - stai spostando costantemente peso serio mantenendo buoni range di ripetizioni.

    *Consiglio per la prossima volta:* Considera di aggiungere una serie in più ai tuoi glute kickbacks o prova a spingere per 13-14 ripetizioni a 25 kg per mantenere quel sovraccarico progressivo. Stai costruendo vera forza qui - continua a presentarti e i risultati seguiranno!
    """

    static let sampleSummaryJapanese = """
    *今日は素晴らしい下半身セッションでした！* 臀筋に焦点を当てた3つのエクササイズを実施し、本当の筋力向上を示しました。
    
    *ヒップスラストで新記録達成！* *147kgで3セット8回*を粉砕しました — これは16日前の以前のベスト145kgから2kgのジャンプです。122kgで14回のウォームアップセットも賢いプログラミングでした。ケーブルステップアップも順調に進歩しました：*25kgで3セット12回*まで到達し、8日前のベスト重量と同じですが、より良いボリュームです。
    
    グルートキックバックでは、*23kgと25kgで12回*を達成 - 前回のセッションのベスト重量と同じです。
    
    これらの臀筋主導の動作で素晴らしい一貫性を築いており、砂時計型の体型目標と完璧に一致しています。ヒップスラストの進歩は特に印象的です - 良い回数範囲を維持しながら着実に重い重量を動かしています。

    *次回へのヒント：* グルートキックバックにもう1セット追加するか、25kgで13-14回を目指して漸進的過負荷を維持することを検討してください。ここで本当の筋力を構築しています - 継続して取り組めば結果がついてきます！
    """

    static let sampleSummaryKorean = """
    *오늘 훌륭한 하체 세션이었습니다!* 둔근에 초점을 맞춘 세 가지 운동을 수행했고 실질적인 근력 향상을 보여주었습니다.
    
    *힙 스러스트에서 새로운 개인 기록!* *147kg으로 3세트 8회*를 압도했습니다 — 이는 16일 전 이전 최고 기록인 145kg에서 2kg 상승한 것입니다. 122kg로 14회 워밍업 세트도 현명한 프로그래밍이었습니다. 케이블 스텝업도 잘 진행되었습니다: *25kg으로 3세트 12회*까지 도달했으며, 이는 8일 전 최고 중량과 같지만 더 나은 볼륨입니다.
    
    글루트 킥백의 경우 *23kg과 25kg으로 12회*를 달성했습니다 - 지난 세션의 최고 중량과 동일합니다.
    
    이러한 둔근 주도 동작에서 훌륭한 일관성을 구축하고 있으며, 이는 모래시계 체형 목표와 완벽하게 일치합니다. 힙 스러스트 진행은 특히 인상적입니다 - 좋은 반복 범위를 유지하면서 꾸준히 무거운 중량을 움직이고 있습니다.

    *다음을 위한 팁:* 글루트 킥백에 세트를 하나 더 추가하거나 25kg으로 13-14회를 목표로 하여 점진적 과부하를 유지하는 것을 고려하세요. 여기서 진정한 힘을 키우고 있습니다 - 계속 나타나면 결과가 따라올 것입니다!
    """

    static let sampleSummaryPortuguese = """
    *Sessão sólida de treino inferior hoje!* Você realizou três exercícios focados nos glúteos e mostrou uma progressão real de força.
    
    *Novo recorde pessoal em hip thrusts!* Você arrasou com *3 séries de 8 repetições com 147 kg* — isso é um salto de 2 kg em relação ao seu melhor anterior de 145 kg (16 dias atrás). Aquele set de aquecimento com 122 kg por 14 repetições também foi uma programação inteligente. Seus cable step-ups também progrediram bem: você chegou a *3 séries de 12 com 25 kg*, o que iguala seu melhor peso de 8 dias atrás, mas com melhor volume.
    
    Para glute kickbacks, você alcançou *23 e 25 kg por 12 repetições* - igualando seu melhor peso da sua última sessão.
    
    Você está construindo uma ótima consistência nesses movimentos dominados pelos glúteos, o que se alinha perfeitamente com seus objetivos de forma de ampulheta. A progressão nos hip thrusts é especialmente impressionante - você está movendo consistentemente peso sério enquanto mantém boas faixas de repetições.

    *Dica para a próxima vez:* Considere adicionar mais uma série aos seus glute kickbacks ou tentar alcançar 13-14 repetições com 25 kg para manter essa sobrecarga progressiva. Você está construindo força real aqui - continue aparecendo e os resultados seguirão!
    """

    static let sampleSummaryGerman = """
    *Solide Unterkörper-Einheit heute!* Du hast drei auf die Gesäßmuskulatur fokussierte Übungen absolviert und echte Kraftsteigerung gezeigt.
    
    *Neuer persönlicher Rekord bei Hip Thrusts!* Du hast *3 Sätze à 8 Wiederholungen mit 147 kg* gemeistert — das ist ein Sprung von 2 kg gegenüber deinem vorherigen Bestwert von 145 kg (vor 16 Tagen). Dieser Aufwärmsatz mit 122 kg für 14 Wiederholungen war ebenfalls eine intelligente Programmierung. Deine Cable Step-ups haben sich auch gut entwickelt: du hast *3 Sätze à 12 mit 25 kg* erreicht, was deinem besten Gewicht von vor 8 Tagen entspricht, aber mit besserem Volumen.
    
    Bei Glute Kickbacks hast du *23 und 25 kg für 12 Wiederholungen* erreicht - entspricht deinem besten Gewicht von deiner letzten Einheit.
    
    Du baust großartige Konstanz bei diesen gesäßmuskel-dominierten Bewegungen auf, was perfekt zu deinen Sanduhrfigur-Zielen passt. Die Hip Thrust-Progression ist besonders beeindruckend - du bewegst stetig ernsthaftes Gewicht, während du gute Wiederholungsbereiche beibehältst.

    *Tipp für das nächste Mal:* Erwäge, einen weiteren Satz zu deinen Glute Kickbacks hinzuzufügen oder versuche, 13-14 Wiederholungen mit 25 kg zu schaffen, um diese progressive Überlastung aufrechtzuerhalten. Du baust hier echte Kraft auf - mach weiter so und die Ergebnisse werden folgen!
    """

    static let sampleSummarySwedish = """
    *Solidt pass för underkroppen idag!* Du genomförde tre övningar med fokus på gluteus och visade verklig styrkeutveckling.
    
    *Nytt personligt rekord i hip thrusts!* Du krossade *3 set om 8 repetitioner med 147 kg* — det är en ökning på 2 kg från ditt tidigare bästa på 145 kg (för 16 dagar sedan). Det uppvärmningssetet med 122 kg i 14 repetitioner var också smart programmerat. Dina cable step-ups utvecklades också bra: du arbetade dig upp till *3 set om 12 med 25 kg*, vilket matchar din tidigare bästa vikt från för 8 dagar sedan men med bättre volym.
    
    För glute kickbacks nådde du *23 och 25 kg i 12 repetitioner* - matchar din bästa vikt från ditt senaste pass.
    
    Du bygger upp utmärkt konsistens i dessa gluteus-dominanta rörelser, vilket stämmer perfekt överens med dina timglasfigur-mål. Hip thrust-progressionen är särskilt imponerande - du lyfter stadigt seriös vikt samtidigt som du bibehåller bra repetitionsintervall.

    *Tips till nästa gång:* Överväg att lägga till ett set till dina glute kickbacks eller försök nå 13-14 repetitioner med 25 kg för att hålla den progressiva överbelastningen igång. Du bygger verklig styrka här - fortsätt visa upp och resultaten kommer följa!
    """

    static var previews: some View {
        let sampleDate = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 30))!

        Group {
            // English
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryEnglish)
                .previewDisplayName("English")

            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryEnglish)
                .preferredColorScheme(.dark)
                .previewDisplayName("English (Dark)")

            // Romanian
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryRomanian)
                .environment(\.locale, Locale(identifier: "ro"))
                .previewDisplayName("Romanian")

            // Spanish
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummarySpanish)
                .environment(\.locale, Locale(identifier: "es"))
                .previewDisplayName("Spanish")

            // French
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryFrench)
                .environment(\.locale, Locale(identifier: "fr"))
                .previewDisplayName("French")

            // Italian
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryItalian)
                .environment(\.locale, Locale(identifier: "it"))
                .previewDisplayName("Italian")

            // Japanese
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryJapanese)
                .environment(\.locale, Locale(identifier: "ja"))
                .previewDisplayName("Japanese")

            // Korean
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryKorean)
                .environment(\.locale, Locale(identifier: "ko"))
                .previewDisplayName("Korean")

            // Portuguese
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryPortuguese)
                .environment(\.locale, Locale(identifier: "pt"))
                .previewDisplayName("Portuguese")

            // German
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummaryGerman)
                .environment(\.locale, Locale(identifier: "de"))
                .previewDisplayName("German")

            // Swedish
            WorkoutSummaryViewContent(date: sampleDate, summary: sampleSummarySwedish)
                .environment(\.locale, Locale(identifier: "sv"))
                .previewDisplayName("Swedish")
        }
    }
}
