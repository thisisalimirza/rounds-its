//
//  ShelfSampleBackend.swift
//  Rounds
//
//  DEBUG only. Launch with `-shelfSample` to run Shelf Prep and Step 1 Prep
//  on in-memory sample questions: nothing is read from or written to
//  Supabase. It follows the server functions' rules (free plan, reveal,
//  timed scoring) closely enough for screenshots and UI checks.
//

#if DEBUG
import Foundation
import Supabase

@MainActor
final class SampleShelfBackend: ShelfBackend {
    static let shared = SampleShelfBackend()

    private struct Item {
        let bank: ShelfBankItem
        let stem: String
        let choices: [ShelfChoice]
        let correct: String
        let objective: String
    }

    private var items: [String: Item] = [:]
    private var bankItems: [ShelfBankItem] = []
    private var blockRows: [String: ShelfBlockInfo] = [:]
    private var blockQuestions: [String: [String]] = [:]
    private var answerRows: [String: [ShelfAnswer]] = [:]
    private var historyRows: [ShelfHistoryRow] = []
    private var drillsOn = false
    private var resources: [String] = ["sketchy_micro"]
    /// Free plan by default, like most players; `-shelfSamplePro` shows Pro.
    private let locked = !(ProcessInfo.processInfo.arguments.contains("-shelfSamplePro")
                           || UserDefaults.standard.bool(forKey: "shelfSamplePro"))

    private init() { seed() }

    // MARK: Content

    private static func choices(_ list: [(String, String)]) -> [ShelfChoice] {
        zip(["A", "B", "C", "D", "E"], list).map { ShelfChoice(label: $0, text: $1.0, explanation: $1.1) }
    }

    private func seed() {
        var qid = 1
        func add(_ clerkship: String, _ topic: String, discipline: String = "", system: String = "",
                 _ stem: String, _ choices: [(String, String)], _ correct: String, _ objective: String) {
            let id = UUID().uuidString.lowercased()
            let b = ShelfBankItem(id: id, qid: qid, clerkship: clerkship, topic: topic, discipline: discipline, system: system)
            items[id] = Item(bank: b, stem: stem, choices: Self.choices(choices), correct: correct, objective: objective)
            bankItems.append(b)
            qid += 1
        }

        add("im", "Cardiology",
            "A 64-year-old man comes to the emergency department 40 minutes after the onset of crushing substernal chest pressure that radiates to his jaw. He has hypertension and type 2 diabetes mellitus. Pulse is 96/min and blood pressure is 148/88 mm Hg. An ECG shows 3-mm ST-segment elevations in leads II, III and aVF with reciprocal ST depression in leads I and aVL. A catheterization laboratory 20 minutes away can perform an intervention within 60 minutes.\n\nWhich of the following is the most appropriate next step in management?",
            [("Exercise stress test", "Stress testing is contraindicated during an acute coronary syndrome."),
             ("Alteplase infusion", "Fibrinolysis is for STEMI when primary PCI can't be done within 120 minutes of first medical contact."),
             ("Coronary CT angiography", "CT angiography delays reperfusion in a patient who already meets STEMI criteria."),
             ("Emergency percutaneous coronary intervention", "Primary PCI within 120 minutes of first medical contact is the preferred reperfusion strategy for STEMI."),
             ("Serial troponins before deciding on therapy", "STEMI is diagnosed on the ECG; waiting for biomarkers delays reperfusion.")],
            "D", "In STEMI, primary PCI within 120 minutes of first medical contact is preferred over fibrinolysis.")
        add("im", "Nephrology",
            "A 58-year-old woman has had nausea and fatigue for 3 days after starting a new medication for hypertension. Serum potassium is 6.4 mEq/L and creatinine is 1.9 mg/dL (baseline 1.1 mg/dL). An ECG shows peaked T waves without QRS widening.\n\nWhich of the following medications most likely caused these findings?",
            [("Amlodipine", "Calcium channel blockers do not raise potassium."),
             ("Hydrochlorothiazide", "Thiazides cause hypokalemia, not hyperkalemia."),
             ("Lisinopril", "ACE inhibitors lower aldosterone and efferent arteriolar tone, causing hyperkalemia and a rise in creatinine."),
             ("Metoprolol", "Beta-blockers can raise potassium slightly but don't explain the creatinine rise."),
             ("Doxazosin", "Alpha-blockers do not affect potassium or GFR.")],
            "C", "ACE inhibitors can cause hyperkalemia and an acute rise in creatinine, especially with renal artery stenosis or CKD.")
        add("im", "Endocrinology",
            "A 34-year-old woman has had palpitations, heat intolerance and a 5-kg weight loss over 2 months. Her thyroid is diffusely enlarged and nontender, and she has proptosis. TSH is undetectable and free T4 is elevated.\n\nWhich of the following is the most likely cause?",
            [("Toxic multinodular goiter", "Nodular, not diffuse, and no eye findings."),
             ("Graves disease", "TSH-receptor antibodies cause a diffuse goiter, hyperthyroidism and ophthalmopathy."),
             ("Subacute granulomatous thyroiditis", "The gland is tender, usually after a viral illness."),
             ("Hashimoto thyroiditis", "Usually causes hypothyroidism."),
             ("Factitious thyrotoxicosis", "The gland is small, and there's no proptosis.")],
            "B", "Diffuse goiter with ophthalmopathy and hyperthyroidism is Graves disease.")
        add("im", "Infectious Disease",
            "A 22-year-old college student has had fever, headache and neck stiffness for 12 hours. Temperature is 39.4°C (103°F). There is a petechial rash on the legs. Kernig sign is positive.\n\nAfter blood cultures are drawn, which of the following is the most appropriate next step?",
            [("CT of the head", "Imaging first is needed only with focal deficits, papilledema, seizures or immunocompromise, and it must not delay antibiotics."),
             ("Ceftriaxone and vancomycin", "Empiric antibiotics should start immediately in suspected bacterial meningitis."),
             ("Lumbar puncture, then wait for Gram stain", "Antibiotics should not wait for CSF results."),
             ("Oral amoxicillin", "Oral therapy is inadequate for meningitis."),
             ("Acyclovir alone", "Acyclovir covers HSV encephalitis but not meningococcus.")],
            "B", "Start empiric antibiotics immediately in suspected bacterial meningitis; never delay them for imaging or CSF.")
        add("im", "Pulmonology",
            "A 70-year-old man with a 50-pack-year smoking history has progressive dyspnea. Spirometry shows FEV1/FVC 0.58 with no change after a bronchodilator. Diffusing capacity is reduced.\n\nWhich of the following is the most likely diagnosis?",
            [("Asthma", "Asthma is reversible with a bronchodilator and DLCO is normal or high."),
             ("Emphysema", "Fixed obstruction with low DLCO in a heavy smoker points to emphysema."),
             ("Idiopathic pulmonary fibrosis", "Restrictive, with a normal or high FEV1/FVC."),
             ("Obesity hypoventilation", "Restrictive pattern with normal DLCO."),
             ("Pulmonary embolism", "Spirometry is usually normal.")],
            "B", "Irreversible obstruction with a low DLCO suggests emphysema.")
        add("im", "Gastroenterology",
            "A 45-year-old man has had black, tarry stools for 2 days. He takes ibuprofen daily for back pain. Pulse is 112/min and blood pressure is 96/60 mm Hg.\n\nAfter starting intravenous fluids, which of the following is the most appropriate next step?",
            [("Colonoscopy", "Melena points to an upper GI source."),
             ("Intravenous proton pump inhibitor and upper endoscopy", "Suspected bleeding peptic ulcer: resuscitate, start an IV PPI and perform endoscopy within 24 hours."),
             ("CT angiography of the abdomen", "Used for brisk lower GI bleeding or when endoscopy fails."),
             ("Tagged red blood cell scan", "Too slow for an unstable upper GI bleed."),
             ("Observation and repeat hemoglobin in 24 hours", "He is tachycardic and hypotensive; he needs active management.")],
            "B", "Upper GI bleeding from an NSAID ulcer is managed with resuscitation, an IV PPI and early endoscopy.")
        add("im", "Hematology",
            "A 29-year-old woman has fatigue. Hemoglobin is 9.8 g/dL, MCV 72 µm³, ferritin 8 ng/mL and RDW 17%. She has heavy menstrual periods.\n\nWhich of the following is the most likely diagnosis?",
            [("Anemia of chronic disease", "Ferritin is normal or high."),
             ("Beta-thalassemia minor", "RDW is normal and ferritin is normal."),
             ("Iron deficiency anemia", "Microcytosis, a low ferritin and a high RDW with menorrhagia."),
             ("Sideroblastic anemia", "Ferritin is high."),
             ("Vitamin B12 deficiency", "Macrocytic.")],
            "C", "A low ferritin is the most specific test for iron deficiency.")
        add("im", "Rheumatology",
            "A 55-year-old man wakes with a red, hot, swollen first metatarsophalangeal joint after a night of heavy drinking. Joint aspiration shows needle-shaped, negatively birefringent crystals.\n\nWhich of the following is the most appropriate treatment for this attack?",
            [("Allopurinol", "Not started during an acute flare without anti-inflammatory cover."),
             ("Indomethacin", "NSAIDs, colchicine or glucocorticoids treat an acute gout flare."),
             ("Probenecid", "A uricosuric for prevention, not acute attacks."),
             ("Febuxostat", "A urate-lowering drug for prevention."),
             ("Intravenous antibiotics", "Crystals without infection don't need antibiotics.")],
            "B", "Treat acute gout with an NSAID, colchicine or a glucocorticoid; urate-lowering therapy is for prevention.")

        add("psych", "Mood Disorders",
            "A 31-year-old woman has had low mood, poor sleep, low energy and loss of interest in her hobbies for 6 weeks. She has no history of mania.\n\nWhich of the following is the most appropriate first-line medication?",
            [("Lithium", "For bipolar disorder."), ("Sertraline", "SSRIs are first-line for major depressive disorder."),
             ("Haloperidol", "An antipsychotic."), ("Lorazepam", "Doesn't treat depression."), ("Methylphenidate", "Not first-line.")],
            "B", "SSRIs are first-line pharmacotherapy for major depressive disorder.")
        add("psych", "Substance Use",
            "A 40-year-old man is brought in 48 hours after his last drink with tremor, sweating, tachycardia and visual hallucinations.\n\nWhich of the following is the most appropriate treatment?",
            [("Haloperidol alone", "Lowers the seizure threshold."), ("Chlordiazepoxide", "Benzodiazepines treat alcohol withdrawal."),
             ("Naltrexone", "For maintenance, not withdrawal."), ("Disulfiram", "For maintenance."), ("Thiamine alone", "Needed, but doesn't treat withdrawal.")],
            "B", "Benzodiazepines are the treatment of choice for alcohol withdrawal.")

        add("step1", "Bugs", discipline: "micro", system: "resp_renal",
            "A 6-year-old boy has a sore throat and fever. Two weeks later he has cola-colored urine and periorbital edema. Serum C3 is low.\n\nWhich of the following is the mechanism of his renal disease?",
            [("Direct bacterial invasion of the glomerulus", "No organisms are in the kidney."),
             ("Immune complex deposition", "Post-streptococcal glomerulonephritis is a type III hypersensitivity reaction."),
             ("Anti-GBM antibodies", "That is Goodpasture syndrome."),
             ("Podocyte effacement", "Minimal change disease."),
             ("Exotoxin-mediated injury", "Exotoxins don't cause this.")],
            "B", "Post-streptococcal glomerulonephritis is an immune complex (type III) disease with low complement.")
        add("step1", "Drugs", discipline: "pharm", system: "cv",
            "A 60-year-old man starts a drug for heart failure that blocks the mineralocorticoid receptor. He later develops gynecomastia.\n\nWhich drug was started?",
            [("Furosemide", "Loop diuretic."), ("Spironolactone", "Antiandrogen effects cause gynecomastia."),
             ("Eplerenone", "Selective; gynecomastia is rare."), ("Lisinopril", "ACE inhibitor."), ("Digoxin", "Can rarely cause it, but it doesn't block the receptor.")],
            "B", "Spironolactone blocks androgen receptors too, causing gynecomastia; eplerenone is selective.")
        add("step1", "Metabolism", discipline: "biochem", system: "multi",
            "A 3-month-old has a cabbage-like odor and seizures after a protein-rich feed. Plasma tyrosine is high.\n\nWhich enzyme is most likely deficient?",
            [("Phenylalanine hydroxylase", "PKU: high phenylalanine, musty odor."), ("Fumarylacetoacetate hydrolase", "Tyrosinemia type I."),
             ("Homogentisate oxidase", "Alkaptonuria."), ("Branched-chain ketoacid dehydrogenase", "Maple syrup urine disease."), ("Cystathionine synthase", "Homocystinuria.")],
            "B", "Tyrosinemia type I is a deficiency of fumarylacetoacetate hydrolase.")

        // Counts like a full bank, so the landing reads like production.
        for ck in ShelfCatalog.clerkships.map(\.key) {
            let have = bankItems.filter { $0.clerkship == ck }.count
            let topics = Array(ShelfCatalog.blueprint[ck]?.keys ?? [:].keys)
            for i in have..<65 {
                bankItems.append(ShelfBankItem(id: UUID().uuidString.lowercased(), qid: 1000 + bankItems.count, clerkship: ck,
                                               topic: topics.isEmpty ? "General" : topics[i % topics.count], discipline: "", system: ""))
            }
        }

        // A suspended block and a finished one.
        let im = bankItems.filter { $0.clerkship == "im" && items[$0.id] != nil }
        let suspendedID = makeBlock(clerkship: "im", exam: "shelf", scope: nil, mode: "tutor", kind: "standard",
                                    ids: im.map(\.id), daysAgo: 1)
        answer(suspendedID, 0, "D", submit: true)
        answer(suspendedID, 1, "A", submit: true)
        blockRows[suspendedID] = blockRows[suspendedID].map { copy($0, status: "suspended", index: 2, elapsed: 214) }

        let psych = bankItems.filter { $0.clerkship == "psych" && items[$0.id] != nil }
        let doneID = makeBlock(clerkship: "psych", exam: "shelf", scope: nil, mode: "timed", kind: "standard",
                               ids: psych.map(\.id), daysAgo: 3)
        answer(doneID, 0, "B", submit: false)
        answer(doneID, 1, "A", submit: false)
        _ = endBlock(doneID, index: 1, elapsed: 151)
    }

    private func copy(_ b: ShelfBlockInfo, status: String? = nil, index: Int? = nil, elapsed: Int? = nil, correct: Int? = nil, completedAt: String? = nil) -> ShelfBlockInfo {
        ShelfBlockInfo(id: b.id, exam: b.exam, clerkship: b.clerkship, scope: b.scope, mode: b.mode, kind: b.kind,
                       status: status ?? b.status, time_limit_sec: b.time_limit_sec, elapsed_sec: elapsed ?? b.elapsed_sec,
                       current_index: index ?? b.current_index, correct_count: correct ?? b.correct_count,
                       created_at: b.created_at, completed_at: completedAt ?? b.completed_at)
    }

    private func stamp(_ d: Date = Date()) -> String { ISO8601DateFormatter().string(from: d) }

    @discardableResult
    private func makeBlock(id: String = UUID().uuidString.lowercased(), clerkship: String, exam: String, scope: ShelfScope?,
                           mode: String, kind: String, ids: [String], daysAgo: Double = 0) -> String {
        blockRows[id] = ShelfBlockInfo(id: id, exam: exam, clerkship: clerkship, scope: scope, mode: mode, kind: kind,
                                       status: "active", time_limit_sec: mode == "timed" ? ids.count * ShelfCatalog.secondsPerItem : 0,
                                       elapsed_sec: 0, current_index: 0, correct_count: nil,
                                       created_at: stamp(Date().addingTimeInterval(-daysAgo * 86_400)), completed_at: nil)
        blockQuestions[id] = ids
        answerRows[id] = ids.enumerated().map {
            ShelfAnswer(question_id: $1, position: $0, selected: nil, is_correct: nil, marked: false, struck: [], note: "", time_sec: 0)
        }
        return id
    }

    private func answer(_ block: String, _ pos: Int, _ sel: String, submit: Bool) {
        guard let qid = blockQuestions[block]?[pos], let item = items[qid] else { return }
        answerRows[block]?[pos].selected = sel
        answerRows[block]?[pos].time_sec = 40 + pos * 17
        let timed = blockRows[block]?.mode == "timed"
        answerRows[block]?[pos].is_correct = (timed || submit) ? sel == item.correct : nil
        historyRows.append(ShelfHistoryRow(question_id: qid, clerkship: item.bank.clerkship, topic: item.bank.topic, selected: sel,
                                           is_correct: sel == item.correct, marked: false, time_sec: 40, answered_at: stamp(), created_at: stamp()))
    }

    private func endBlock(_ id: String, index: Int, elapsed: Int) -> ShelfFinishResult {
        guard let b = blockRows[id] else { return ShelfFinishResult(ok: false, error: "Block not found.") }
        if b.status == "completed" { return ShelfFinishResult(ok: true, status: "completed") }
        var n = 0
        for i in answerRows[id]?.indices ?? 0..<0 {
            let a = answerRows[id]![i]
            let key = items[a.question_id]?.correct
            answerRows[id]![i].is_correct = a.selected.map { $0 == key }
            if answerRows[id]![i].is_correct == true { n += 1 }
        }
        blockRows[id] = copy(b, status: "completed", index: index, elapsed: elapsed, correct: n, completedAt: stamp())
        return ShelfFinishResult(ok: true, status: "completed", correct_count: n)
    }

    // MARK: ShelfBackend

    private func pause() async { try? await Task.sleep(for: .milliseconds(250)) }

    func bank(_ exam: ShelfExam) async throws -> ShelfBank {
        await pause()
        let list = bankItems.filter { exam == .step1 ? $0.clerkship == "step1" : $0.clerkship != "step1" }
        return ShelfBank(ok: true, locked: locked, items: list)
    }

    func history(_ exam: ShelfExam) async throws -> [ShelfHistoryRow] {
        historyRows.filter { exam == .step1 ? $0.clerkship == "step1" : $0.clerkship != "step1" }
    }

    func blocks(_ exam: ShelfExam) async throws -> [ShelfBlockSummary] {
        blockRows.values.filter { ($0.exam ?? "shelf") == exam.rawValue }
            .sorted { $0.created_at > $1.created_at }
            .map { ShelfBlockSummary(id: $0.id, clerkship: $0.clerkship, exam: $0.exam, scope: $0.scope, mode: $0.mode, kind: $0.kind,
                                     question_ids: blockQuestions[$0.id] ?? [], status: $0.status, correct_count: $0.correct_count,
                                     created_at: $0.created_at, current_index: $0.current_index) }
    }

    func drillsEnabled() async throws -> Bool { drillsOn }
    func setDrillsEnabled(_ on: Bool) async throws -> Bool { drillsOn = on; return on }
    func step1Resources() async throws -> [String] { resources }
    func saveStep1Resources(_ keys: [String]) async throws -> [String] { resources = keys; return keys }

    func createBlock(id: UUID, exam: ShelfExam, clerkship: String, scope: ShelfScope, mode: String, kind: String, questionIDs: [String]) async throws -> ShelfCreateResult {
        await pause()
        let key = id.uuidString.lowercased()
        if blockRows[key] != nil { return ShelfCreateResult(ok: true, id: key) }
        let ck = exam == .step1 ? "step1" : clerkship
        if locked {
            let used = blockRows.values.contains {
                exam == .step1 ? ($0.exam == "step1" && ($0.scope?.discipline ?? "") == (scope.discipline ?? "")) : $0.clerkship == ck
            }
            if used {
                let label = exam == .step1 ? (ShelfCatalog.step1Discipline(scope.discipline ?? "")?.label ?? "mixed") : (ShelfCatalog.clerkship(ck)?.label ?? ck)
                return ShelfCreateResult(ok: false, error: "Your free \(label) block is used. Rounds Pro unlocks unlimited \(exam == .step1 ? "Step 1 " : "")blocks.", upgrade: true)
            }
        }
        // Sample content is small: fill the block from the written items for this area.
        var written = bankItems.filter { $0.clerkship == ck && items[$0.id] != nil && (exam == .shelf || scope.discipline.map { $0.isEmpty } ?? true || $0.discipline == scope.discipline) }
        // Areas with no written sample items borrow the ones that exist, so every card can be tried.
        if written.isEmpty { written = bankItems.filter { items[$0.id] != nil && ($0.clerkship == "step1") == (exam == .step1) } }
        var ids = questionIDs.filter { items[$0] != nil }
        for q in written where !ids.contains(q.id) { ids.append(q.id) }
        if ids.isEmpty { ids = written.map(\.id) }
        ids = Array(ids.prefix(min(locked ? ShelfCatalog.freeBlockSize : ShelfCatalog.maxBlock, max(1, min(questionIDs.count, ids.count)))))
        guard !ids.isEmpty else { return ShelfCreateResult(ok: false, error: "No questions available yet.") }
        let sc: ShelfScope? = exam == .step1 ? ShelfScope(discipline: scope.discipline ?? "", system: scope.system ?? "") : nil
        makeBlock(id: key, clerkship: ck, exam: exam.rawValue, scope: sc, mode: mode, kind: kind, ids: ids)
        return ShelfCreateResult(ok: true, id: key, size: ids.count)
    }

    func load(_ blockID: String) async throws -> ShelfLoad {
        await pause()
        guard let b = blockRows[blockID], let ids = blockQuestions[blockID], let answers = answerRows[blockID] else {
            return ShelfLoad(ok: false, error: "Block not found.")
        }
        let done = b.status == "completed"
        let questions: [ShelfQuestion] = ids.compactMap { id in
            guard let it = items[id] else { return nil }
            let a = answers.first { $0.question_id == id }
            let reveal = done || (b.mode == "tutor" && a?.is_correct != nil)
            return ShelfQuestion(id: id, qid: it.bank.qid, topic: it.bank.topic, stem: it.stem,
                                 choices: reveal ? it.choices : it.choices.map { ShelfChoice(label: $0.label, text: $0.text) },
                                 correct: reveal ? it.correct : nil, objective: reveal ? it.objective : nil)
        }
        var stats: [String: ShelfChoiceStat] = [:]
        if done {
            for id in ids {
                // Everyone's answers, faked: the player's pick plus a typical spread.
                let key = items[id]?.correct ?? "A"
                var spread: [String: Int] = ["A": 18, "B": 10, "C": 16, "D": 8, "E": 12]
                spread[key] = 74
                stats[id] = ShelfChoiceStat(total: spread.values.reduce(0, +), byChoice: spread)
            }
        }
        return ShelfLoad(ok: true, block: b, questions: questions, answers: answers, stats: stats)
    }

    func save(blockID: String, item: [String: AnyJSON], index: Int, elapsed: Int, submit: Bool) async throws -> ShelfSaveResult {
        guard let b = blockRows[blockID] else { return ShelfSaveResult(ok: false, error: "Block not found.") }
        if b.status == "completed" { return ShelfSaveResult(ok: true) }
        guard case let .string(qid)? = item["question_id"], let pos = answerRows[blockID]?.firstIndex(where: { $0.question_id == qid }),
              let it = items[qid] else { return ShelfSaveResult(ok: false, error: "Item not in block.") }
        let locked = b.mode == "tutor" && answerRows[blockID]![pos].is_correct != nil
        if case let .bool(m)? = item["marked"] { answerRows[blockID]![pos].marked = m }
        if case let .array(s)? = item["struck"] {
            answerRows[blockID]![pos].struck = s.compactMap { if case let .string(v) = $0 { return v } else { return nil } }
        }
        if case let .string(n)? = item["note"] { answerRows[blockID]![pos].note = String(n.prefix(4000)) }
        if case let .integer(t)? = item["time_sec"] { answerRows[blockID]![pos].time_sec = max(0, min(36000, t)) }
        var sel: String?
        if !locked, let v = item["selected"] {
            if case let .string(s) = v { sel = s }
            answerRows[blockID]![pos].selected = sel
            answerRows[blockID]![pos].is_correct = (sel != nil && (b.mode == "timed" || submit)) ? sel == it.correct : nil
        }
        blockRows[blockID] = copy(b, status: "active", index: index, elapsed: elapsed)
        if b.mode == "tutor" && (locked || (submit && sel != nil)) {
            return ShelfSaveResult(ok: true, reveal: ShelfReveal(correct: it.correct, choices: it.choices, objective: it.objective))
        }
        return ShelfSaveResult(ok: true)
    }

    func finish(blockID: String, action: String, index: Int, elapsed: Int) async throws -> ShelfFinishResult {
        await pause()
        guard let b = blockRows[blockID] else { return ShelfFinishResult(ok: false, error: "Block not found.") }
        if b.status == "completed" { return ShelfFinishResult(ok: true, status: "completed") }
        if action == "suspend" {
            blockRows[blockID] = copy(b, status: "suspended", index: index, elapsed: elapsed)
            return ShelfFinishResult(ok: true, status: "suspended")
        }
        return endBlock(blockID, index: index, elapsed: elapsed)
    }
}
#endif
