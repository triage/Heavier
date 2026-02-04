import SwiftUI
import MarkdownUI

public struct WorkoutTrendsView: View {
    public let date: Date
    public let trendsText: String

    /// Callback invoked when settings change and cache should be invalidated
    public var onSettingsChanged: (() -> Void)?

    @State private var showSettings = false
    @State private var initialGoal: Settings.Goal?
    @State private var initialUserNotes: String?

    public init(date: Date, trendsText: String, onSettingsChanged: (() -> Void)? = nil) {
        self.date = date
        self.trendsText = trendsText
        self.onSettingsChanged = onSettingsChanged
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(date, format: .dateTime.month(.wide).day().year())
                .sfDisplay(.bold, size: Theme.Font.Size.large)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal)
                .padding(.top)

            ScrollView {
                Markdown(trendsText)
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
struct WorkoutTrendsView_Previews: PreviewProvider {
    static let sampleTextEnglish = """
    Over the past two weeks you've steadily increased volume on pressing movements, but *horizontal pulling has lagged behind*.

    *Highlights:*
    
    • Bench press: good progressive overload — you hit 3 sets of 8 at 185 lbs two sessions ago and maintained volume since.
    
    • Rows: volume decreased last week; consider adding an extra back set to keep balance.

    *Recommendations:*
    1) Add 1–2 sets of rowing or face pulls at the end of your pressing day.
    
    2) If you felt fatigued in the final sets, drop 5–10% of the working weight next session and focus on crisp form.
    
    3) Maintain weekly volume for legs; consider swapping one heavy day for a volume-focused session.

    Recovery notes: sleep and hydration have a strong correlation with recent dips in performance — prioritize 7–8 hours of sleep.

    Keep it up — small, consistent wins add up.
    """

    static let sampleTextRomanian = """
    În ultimele două săptămâni ai crescut constant volumul la mișcările de împingere, dar *tracțiunea orizontală a rămas în urmă*.

    *Puncte importante:*
    
    • Bench press: supraîncărcare progresivă bună — ai realizat 3 seturi de 8 la 84 kg acum două sesiuni și ai menținut volumul de atunci.
    
    • Rowing: volumul a scăzut săptămâna trecută; consideră adăugarea unui set suplimentar pentru spate pentru echilibru.

    *Recomandări:*
    1) Adaugă 1–2 seturi de rowing sau face pulls la sfârșitul zilei de împingere.
    
    2) Dacă te-ai simțit obosit în seturile finale, scade 5–10% din greutatea de lucru în următoarea sesiune și concentrează-te pe formă corectă.
    
    3) Menține volumul săptămânal pentru picioare; consideră schimbarea unei zile grele cu o sesiune axată pe volum.

    Note despre recuperare: somnul și hidratarea au o corelație puternică cu scăderile recente de performanță — prioritizează 7–8 ore de somn.

    Continuă așa — victoriile mici și constante se adună.
    """

    static let sampleTextSpanish = """
    En las últimas dos semanas has aumentado constantemente el volumen en movimientos de empuje, pero *el jalón horizontal se ha quedado atrás*.

    *Aspectos destacados:*
    
    • Press de banca: buena sobrecarga progresiva — completaste 3 series de 8 a 84 kg hace dos sesiones y has mantenido el volumen desde entonces.
    
    • Remo: el volumen disminuyó la semana pasada; considera agregar una serie extra de espalda para mantener el equilibrio.

    *Recomendaciones:*
    1) Agrega 1–2 series de remo o face pulls al final de tu día de empuje.
    
    2) Si te sentiste fatigado en las series finales, reduce 5–10% del peso de trabajo en la próxima sesión y enfócate en la forma precisa.
    
    3) Mantén el volumen semanal para piernas; considera cambiar un día pesado por una sesión enfocada en volumen.

    Notas de recuperación: el sueño y la hidratación tienen una fuerte correlación con las caídas recientes en el rendimiento — prioriza 7–8 horas de sueño.

    Sigue así — las pequeñas victorias consistentes se suman.
    """

    static let sampleTextFrench = """
    Au cours des deux dernières semaines, vous avez régulièrement augmenté le volume sur les mouvements de poussée, mais *les tirages horizontaux ont pris du retard*.

    *Points clés:*
    
    • Développé couché: bonne surcharge progressive — vous avez réalisé 3 séries de 8 à 84 kg il y a deux séances et avez maintenu le volume depuis.
    
    • Rowing: le volume a diminué la semaine dernière; envisagez d'ajouter une série supplémentaire pour le dos pour garder l'équilibre.

    *Recommandations:*
    1) Ajoutez 1–2 séries de rowing ou de face pulls à la fin de votre journée de poussée.
    
    2) Si vous vous êtes senti fatigué dans les dernières séries, réduisez 5–10% du poids de travail à la prochaine séance et concentrez-vous sur une forme impeccable.
    
    3) Maintenez le volume hebdomadaire pour les jambes; envisagez de remplacer une journée lourde par une séance axée sur le volume.

    Notes de récupération: le sommeil et l'hydratation ont une forte corrélation avec les baisses récentes de performance — privilégiez 7–8 heures de sommeil.

    Continuez ainsi — les petites victoires régulières s'accumulent.
    """

    static let sampleTextItalian = """
    Nelle ultime due settimane hai costantemente aumentato il volume sui movimenti di spinta, ma *il tiraggio orizzontale è rimasto indietro*.

    *Punti salienti:*
    
    • Panca piana: buon sovraccarico progressivo — hai completato 3 serie di 8 a 84 kg due sessioni fa e hai mantenuto il volume da allora.
    
    • Rematore: il volume è diminuito la scorsa settimana; considera di aggiungere una serie extra per la schiena per mantenere l'equilibrio.

    *Raccomandazioni:*
    1) Aggiungi 1–2 serie di rematore o face pulls alla fine della tua giornata di spinta.
    
    2) Se ti sei sentito affaticato nelle serie finali, riduci del 5–10% il peso di lavoro nella prossima sessione e concentrati sulla forma precisa.
    
    3) Mantieni il volume settimanale per le gambe; considera di sostituire un giorno pesante con una sessione focalizzata sul volume.

    Note sul recupero: il sonno e l'idratazione hanno una forte correlazione con i recenti cali di prestazione — dai priorità a 7–8 ore di sonno.

    Continua così — le piccole vittorie costanti si sommano.
    """

    static let sampleTextJapanese = """
    過去2週間、プッシュ系の動作でボリュームを着実に増やしてきましたが、*水平プル系が遅れています*。

    *ハイライト:*
    
    • ベンチプレス：良好な漸進的過負荷 — 2セッション前に84kgで3セット8回を達成し、それ以降ボリュームを維持しています。
    
    • ロウ：先週ボリュームが減少しました。バランスを保つために背中の追加セットを検討してください。

    *推奨事項:*
    1) プッシュデーの最後にロウイングまたはフェイスプルを1〜2セット追加してください。
    
    2) 最後のセットで疲労を感じた場合は、次のセッションで作業重量を5〜10%減らし、正確なフォームに集中してください。
    
    3) 脚の週間ボリュームを維持してください。重い日の1つをボリューム重視のセッションに変更することを検討してください。

    回復に関する注意：睡眠と水分補給は最近のパフォーマンス低下と強い相関関係があります — 7〜8時間の睡眠を優先してください。

    その調子で続けてください — 小さく一貫した成功が積み重なります。
    """

    static let sampleTextKorean = """
    지난 2주 동안 푸시 동작의 볼륨을 꾸준히 늘렸지만 *수평 풀링이 뒤처졌습니다*.

    *하이라이트:*
    
    • 벤치 프레스: 좋은 점진적 과부하 — 2세션 전에 84kg로 3세트 8회를 달성했고 이후 볼륨을 유지했습니다.
    
    • 로우: 지난주 볼륨이 감소했습니다. 균형을 유지하기 위해 등 운동 세트를 추가하는 것을 고려하세요.

    *권장사항:*
    1) 푸시 데이 마지막에 로우잉 또는 페이스 풀 1–2세트를 추가하세요.
    
    2) 마지막 세트에서 피로를 느꼈다면 다음 세션에서 작업 중량을 5–10% 줄이고 정확한 자세에 집중하세요.
    
    3) 다리의 주간 볼륨을 유지하세요. 무거운 날 중 하나를 볼륨 중심 세션으로 바꾸는 것을 고려하세요.

    회복 참고사항: 수면과 수분 섭취는 최근 성능 저하와 강한 상관관계가 있습니다 — 7–8시간의 수면을 우선시하세요.

    계속 이렇게 하세요 — 작고 일관된 승리가 쌓입니다.
    """

    static let sampleTextPortuguese = """
    Nas últimas duas semanas você aumentou constantemente o volume em movimentos de empurrar, mas *a puxada horizontal ficou para trás*.

    *Destaques:*
    
    • Supino: boa sobrecarga progressiva — você atingiu 3 séries de 8 com 84 kg há duas sessões e manteve o volume desde então.
    
    • Remada: o volume diminuiu na semana passada; considere adicionar uma série extra de costas para manter o equilíbrio.

    *Recomendações:*
    1) Adicione 1–2 séries de remada ou face pulls no final do seu dia de empurrar.
    
    2) Se você se sentiu fatigado nas séries finais, reduza 5–10% do peso de trabalho na próxima sessão e concentre-se na forma precisa.
    
    3) Mantenha o volume semanal para pernas; considere trocar um dia pesado por uma sessão focada em volume.

    Notas de recuperação: o sono e a hidratação têm uma forte correlação com as quedas recentes no desempenho — priorize 7–8 horas de sono.

    Continue assim — pequenas vitórias consistentes se acumulam.
    """

    static let sampleTextGerman = """
    In den letzten zwei Wochen hast du das Volumen bei Drückbewegungen stetig erhöht, aber *horizontale Zugbewegungen sind zurückgeblieben*.

    *Highlights:*
    
    • Bankdrücken: gute progressive Überlastung — du hast vor zwei Einheiten 3 Sätze à 8 mit 84 kg geschafft und das Volumen seitdem gehalten.
    
    • Rudern: das Volumen ist letzte Woche gesunken; erwäge, einen zusätzlichen Rückensatz hinzuzufügen, um das Gleichgewicht zu halten.

    *Empfehlungen:*
    1) Füge am Ende deines Drücktages 1–2 Sätze Rudern oder Face Pulls hinzu.
    
    2) Wenn du dich in den letzten Sätzen erschöpft gefühlt hast, reduziere das Arbeitsgewicht in der nächsten Einheit um 5–10% und konzentriere dich auf präzise Form.
    
    3) Halte das wöchentliche Volumen für Beine aufrecht; erwäge, einen schweren Tag durch eine volumenorientierte Einheit zu ersetzen.

    Erholungshinweise: Schlaf und Flüssigkeitszufuhr haben eine starke Korrelation mit den jüngsten Leistungseinbußen — priorisiere 7–8 Stunden Schlaf.

    Mach weiter so — kleine, konstante Erfolge summieren sich.
    """

    static let sampleTextSwedish = """
    Under de senaste två veckorna har du stadigt ökat volymen på tryckrörelser, men *horisontella dragövningar har hamnat efter*.

    *Höjdpunkter:*
    
    • Bänkpress: bra progressiv överbelastning — du klarade 3 set om 8 med 84 kg för två pass sedan och har behållit volymen sedan dess.
    
    • Rodd: volymen minskade förra veckan; överväg att lägga till ett extra set för ryggen för att behålla balansen.

    *Rekommendationer:*
    1) Lägg till 1–2 set rodd eller face pulls i slutet av din tryckdag.
    
    2) Om du kände dig trött i de sista seten, minska arbetsbelastningen med 5–10% nästa pass och fokusera på ren teknik.
    
    3) Bibehåll veckovolymen för ben; överväg att byta ut en tung dag mot ett volymfokuserat pass.

    Återhämtningsanteckningar: sömn och vätskeintag har en stark korrelation med de senaste prestationsdipparna — prioritera 7–8 timmars sömn.

    Fortsätt så här — små, konsekventa framsteg summeras.
    """

    static var previews: some View {
        let sampleDate = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 3))!

        Group {
            // English
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextEnglish)
                .previewDisplayName("English")
            
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextEnglish)
                .preferredColorScheme(.dark)
                .previewDisplayName("English (Dark)")

            // Romanian
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextRomanian)
                .environment(\.locale, Locale(identifier: "ro"))
                .previewDisplayName("Romanian")

            // Spanish
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextSpanish)
                .environment(\.locale, Locale(identifier: "es"))
                .previewDisplayName("Spanish")

            // French
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextFrench)
                .environment(\.locale, Locale(identifier: "fr"))
                .previewDisplayName("French")

            // Italian
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextItalian)
                .environment(\.locale, Locale(identifier: "it"))
                .previewDisplayName("Italian")

            // Japanese
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextJapanese)
                .environment(\.locale, Locale(identifier: "ja"))
                .previewDisplayName("Japanese")

            // Korean
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextKorean)
                .environment(\.locale, Locale(identifier: "ko"))
                .previewDisplayName("Korean")

            // Portuguese
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextPortuguese)
                .environment(\.locale, Locale(identifier: "pt"))
                .previewDisplayName("Portuguese")

            // German
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextGerman)
                .environment(\.locale, Locale(identifier: "de"))
                .previewDisplayName("German")

            // Swedish
            WorkoutTrendsView(date: sampleDate, trendsText: sampleTextSwedish)
                .environment(\.locale, Locale(identifier: "sv"))
                .previewDisplayName("Swedish")
        }
        .previewLayout(.sizeThatFits)
    }
}
