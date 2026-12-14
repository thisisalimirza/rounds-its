//
//  ShelfCatalog.swift
//  Rounds
//
//  Shelf Prep and Step 1 Prep: the fixed lists and limits, copied from the
//  web (rounds-web lib/shelf/constants.ts, lib/shelf/blueprint.ts,
//  lib/step1/blueprint.ts). The questions themselves live on the server.
//  If the web changes one of these, change it here too.
//

import Foundation

enum ShelfExam: String, Codable, Sendable {
    case shelf, step1
}

struct ShelfArea: Identifiable, Hashable, Sendable {
    let key: String
    let label: String
    let short: String
    let blurb: String
    /// Step 1 only: the published share of items on the exam.
    var range: ClosedRange<Int>? = nil
    var id: String { key }
}

enum ShelfCatalog {
    /// Seconds per item in timed mode, matching the pace of the real exam.
    static let secondsPerItem = 90
    static let maxBlock = 40
    /// Free plan: one sample block per clerkship (or Step 1 discipline), capped at this size.
    static let freeBlockSize = 10

    static let clerkships: [ShelfArea] = [
        .init(key: "im", label: "Internal Medicine", short: "IM", blurb: "Cardiology, renal, GI, endocrine, ID and more."),
        .init(key: "surgery", label: "Surgery", short: "Surg", blurb: "Trauma, acute abdomen, vascular and post-op care."),
        .init(key: "peds", label: "Pediatrics", short: "Peds", blurb: "Neonates to adolescents, milestones and infections."),
        .init(key: "obgyn", label: "OB/GYN", short: "OB", blurb: "Prenatal care, labor, bleeding and gynecology."),
        .init(key: "psych", label: "Psychiatry", short: "Psych", blurb: "Mood, psychosis, substances and pharmacology."),
        .init(key: "neuro", label: "Neurology", short: "Neuro", blurb: "Stroke, seizures, headache and neuromuscular."),
        .init(key: "fm", label: "Family Medicine", short: "FM", blurb: "Screening, chronic disease and ambulatory care."),
        .init(key: "em", label: "Emergency Medicine", short: "EM", blurb: "Resuscitation, toxicology and trauma."),
    ]

    static func clerkship(_ key: String) -> ShelfArea? { clerkships.first { $0.key == key } }

    static let step1Systems: [ShelfArea] = [
        .init(key: "devel", label: "Human Development", short: "Dev", blurb: "Normal age-related findings and care of the well patient.", range: 1...3),
        .init(key: "heme", label: "Blood & Lymphoreticular/Immune", short: "Heme", blurb: "Anemias, coagulation, leukemias, lymphomas and immunity.", range: 9...13),
        .init(key: "neuro", label: "Behavioral Health & Nervous System", short: "Neuro", blurb: "CNS, special senses, psychiatry and their drugs.", range: 10...14),
        .init(key: "msk", label: "Musculoskeletal, Skin & Subcutaneous", short: "MSK", blurb: "Bone, joint, muscle, skin and connective tissue.", range: 8...12),
        .init(key: "cv", label: "Cardiovascular", short: "CV", blurb: "Hemodynamics, heart disease, vessels and cardiac drugs.", range: 7...11),
        .init(key: "resp_renal", label: "Respiratory & Renal/Urinary", short: "Resp/Renal", blurb: "Lung mechanics, gas exchange, the nephron and acid-base.", range: 11...15),
        .init(key: "gi", label: "Gastrointestinal", short: "GI", blurb: "Gut, liver, pancreas, biliary tree and nutrition.", range: 6...10),
        .init(key: "repro_endo", label: "Reproductive & Endocrine", short: "Repro/Endo", blurb: "Hormones, pregnancy, gonads and endocrine drugs.", range: 12...16),
        .init(key: "multi", label: "Multisystem Processes", short: "Multi", blurb: "Metabolism, genetics, infection, toxicology and pharmacology principles.", range: 8...12),
        .init(key: "biostat", label: "Biostatistics & Epidemiology", short: "Biostat", blurb: "Test characteristics, study design and risk.", range: 4...6),
        .init(key: "social", label: "Social Sciences & Communication", short: "Ethics", blurb: "Ethics, communication, safety and the law.", range: 6...9),
    ]

    static let step1Disciplines: [ShelfArea] = [
        .init(key: "micro", label: "Microbiology", short: "Micro", blurb: "Bugs, toxins, drugs and the patients they show up in.", range: 10...20),
        .init(key: "pharm", label: "Pharmacology", short: "Pharm", blurb: "Mechanisms, adverse effects, interactions and kinetics.", range: 10...20),
        .init(key: "biochem", label: "Biochemistry & Nutrition", short: "Biochem", blurb: "Metabolism, vitamins, storage diseases and molecular biology.", range: 5...15),
        .init(key: "path", label: "Pathology", short: "Path", blurb: "Mechanisms of disease and what they look like.", range: 45...55),
        .init(key: "phys", label: "Physiology", short: "Phys", blurb: "Normal function, and how it breaks.", range: 30...40),
        .init(key: "immuno", label: "Immunology", short: "Immuno", blurb: "Immunodeficiency, hypersensitivity and transplant.", range: 5...15),
        .init(key: "genetics", label: "Genetics", short: "Genetics", blurb: "Inheritance, imprinting and population genetics.", range: 5...10),
        .init(key: "behavioral", label: "Behavioral Sciences", short: "Behavioral", blurb: "Biostatistics, epidemiology and ethics.", range: 10...15),
        .init(key: "anatomy", label: "Gross Anatomy & Embryology", short: "Anatomy", blurb: "Structure and development, tested in clinical context.", range: 10...20),
        .init(key: "histo", label: "Histology & Cell Biology", short: "Histo", blurb: "Cells, tissues and what they look like under the scope.", range: 5...15),
    ]

    static func step1System(_ key: String) -> ShelfArea? { step1Systems.first { $0.key == key } }
    static func step1Discipline(_ key: String) -> ShelfArea? { step1Disciplines.first { $0.key == key } }

    /// The disciplines a student can pick in the bank, in the order the guide recommends.
    static let step1Featured = ["micro", "pharm", "biochem", "path", "phys", "immuno", "genetics", "behavioral"]
    static let step1Ring: [String: String] = ["micro": "Mi", "pharm": "Ph", "biochem": "Bc", "path": "Pa", "phys": "Py", "immuno": "Im", "genetics": "Ge", "behavioral": "Bx"]

    struct Resource: Identifiable, Sendable {
        let key: String
        let label: String
        let unlocks: String
        let note: String
        var id: String { key }
    }

    /// Foundation resources the Step 1 guide checklist tracks (`step1_guide_progress.resources`).
    static let step1Resources: [Resource] = [
        .init(key: "sketchy_micro", label: "Sketchy Micro", unlocks: "micro", note: "Start our microbiology and ID questions."),
        .init(key: "sketchy_pharm", label: "Sketchy Pharm", unlocks: "pharm", note: "Start our pharmacology questions."),
        .init(key: "pixorize", label: "Pixorize Biochem", unlocks: "biochem", note: "Start our biochemistry questions."),
    ]

    /// Topic weights per clerkship: items each topic deserves in a 65-item bank
    /// (NBME subject exam outlines). Block assembly favours the topic furthest
    /// below its share. Topics not listed weigh 1.
    static let blueprint: [String: [String: Double]] = [
        "im": ["Cardiology": 9, "Infectious Disease": 7, "Pulmonology": 6, "Gastroenterology": 6, "Nephrology": 6, "Endocrinology": 6, "Hematology": 4, "Oncology": 2, "Rheumatology": 4, "Neurology": 3, "Women's and Men's Health": 3, "Preventive and Geriatric Care": 3, "Dermatology": 2, "Behavioral Health": 2, "Ethics and Biostatistics": 2],
        "surgery": ["General Surgery": 13, "Trauma": 8, "Postoperative": 6, "Vascular": 6, "Cardiothoracic": 4, "Breast": 4, "Endocrine Surgery": 4, "Urology": 4, "Orthopedics": 4, "Critical Care": 4, "Pediatric Surgery": 3, "Neurosurgery": 3, "Burns": 2],
        "peds": ["Infectious Disease": 8, "Neonatology": 7, "Gastroenterology": 6, "Development": 5, "Respiratory": 5, "Cardiology": 4, "Nephrology and Urology": 4, "Neurology": 4, "Endocrinology": 4, "Genetics": 4, "Hematology": 4, "Musculoskeletal": 3, "Adolescent": 3, "Oncology": 2, "Immunology and Allergy": 2],
        "obgyn": ["Obstetric Complications": 9, "Prenatal Care": 6, "Labor and Delivery": 6, "Medical Conditions in Pregnancy": 5, "Postpartum": 4, "Gynecologic Oncology": 7, "Menstrual and Endocrine": 6, "Gynecologic Infections": 5, "Breast": 4, "Contraception": 4, "Menopause and Infertility": 4, "Benign Gynecology": 4, "Ethics and Communication": 1],
        "psych": ["Mood Disorders": 9, "Substance Use": 8, "Pharmacology": 7, "Psychotic Disorders": 6, "Anxiety Disorders": 6, "Neurocognitive": 5, "Child Psychiatry": 5, "Trauma Disorders": 3, "Personality Disorders": 3, "Eating Disorders": 3, "Somatic Disorders": 3, "Ethics and Law": 3, "Suicide and Emergencies": 2, "Sleep and Sexual Disorders": 2],
        "neuro": ["Stroke": 10, "Neuromuscular": 8, "Seizure": 7, "Headache": 5, "Movement Disorders": 5, "Dementia": 5, "Demyelinating": 4, "Spine": 4, "Neuro-infectious": 4, "Head Trauma and Coma": 4, "Neuro-oncology": 3, "Neuro-ophthalmology": 2, "Pediatric Neurology": 2, "Sleep": 2],
        "fm": ["Preventive Care": 8, "Musculoskeletal": 6, "Respiratory": 5, "Infectious Disease": 5, "Behavioral Health": 5, "Hypertension": 4, "Diabetes": 4, "Dermatology": 4, "Women's Health": 4, "Vaccines": 3, "Lipids": 3, "Cardiovascular": 3, "Endocrinology": 3, "Gastroenterology": 3, "Geriatrics": 3, "Men's Health and Urology": 2],
        "em": ["Trauma": 9, "Toxicology": 8, "Cardiology": 7, "Resuscitation": 5, "Abdominal": 5, "Infectious Disease": 5, "Neurology": 5, "Respiratory": 4, "Environmental": 3, "OB/GYN Emergencies": 3, "Pediatric Emergencies": 3, "Musculoskeletal": 3, "Metabolic and Renal": 3, "Allergy": 2],
    ]

    /// The web shows question ids offset by 4000.
    static func displayQid(_ qid: Int) -> String { String(4000 + qid) }

    /// The block's title: the clerkship, or "Step 1 · discipline · system".
    static func blockLabel(exam: String, clerkship: String, discipline: String, system: String) -> String {
        if exam == ShelfExam.step1.rawValue || clerkship == "step1" {
            var s = "Step 1 · " + (step1Discipline(discipline)?.label ?? "Mixed")
            if let sys = step1System(system), !system.isEmpty { s += " · " + sys.short }
            return s
        }
        return self.clerkship(clerkship)?.label ?? clerkship
    }

    // MARK: Lab reference (standard adult ranges; the usual teaching values)

    struct LabRow: Hashable, Sendable { let name: String; let range: String; var si: String? = nil }
    struct LabGroup: Hashable, Sendable { let title: String; let rows: [LabRow] }
    struct LabTab: Hashable, Sendable { let tab: String; let groups: [LabGroup] }

    static let labValues: [LabTab] = [
        LabTab(tab: "Serum", groups: [
            LabGroup(title: "Electrolytes", rows: [
                .init(name: "Sodium (Na+)", range: "136–146 mEq/L", si: "136–146 mmol/L"),
                .init(name: "Potassium (K+)", range: "3.5–5.0 mEq/L", si: "3.5–5.0 mmol/L"),
                .init(name: "Chloride (Cl−)", range: "95–105 mEq/L", si: "95–105 mmol/L"),
                .init(name: "Bicarbonate (HCO3−)", range: "22–28 mEq/L", si: "22–28 mmol/L"),
                .init(name: "Magnesium (Mg2+)", range: "1.5–2.0 mEq/L", si: "0.75–1.0 mmol/L"),
                .init(name: "Calcium, total", range: "8.4–10.2 mg/dL", si: "2.1–2.6 mmol/L"),
                .init(name: "Phosphorus", range: "3.0–4.5 mg/dL", si: "1.0–1.5 mmol/L"),
            ]),
            LabGroup(title: "Renal and metabolic", rows: [
                .init(name: "Urea nitrogen (BUN)", range: "7–18 mg/dL", si: "2.5–6.4 mmol/L"),
                .init(name: "Creatinine", range: "0.6–1.2 mg/dL", si: "53–106 µmol/L"),
                .init(name: "Glucose, fasting", range: "70–100 mg/dL", si: "3.8–5.6 mmol/L"),
                .init(name: "Hemoglobin A1c", range: "≤ 6%", si: "≤ 42 mmol/mol"),
                .init(name: "Osmolality", range: "275–295 mOsm/kg H2O"),
                .init(name: "Uric acid", range: "3.0–8.2 mg/dL", si: "0.18–0.48 mmol/L"),
                .init(name: "Lactate", range: "0.5–2.2 mmol/L"),
            ]),
            LabGroup(title: "Liver and pancreas", rows: [
                .init(name: "Alanine aminotransferase (ALT)", range: "10–40 U/L"),
                .init(name: "Aspartate aminotransferase (AST)", range: "12–38 U/L"),
                .init(name: "Alkaline phosphatase", range: "25–100 U/L"),
                .init(name: "Bilirubin, total", range: "0.1–1.0 mg/dL", si: "2–17 µmol/L"),
                .init(name: "Bilirubin, direct", range: "0.0–0.3 mg/dL", si: "0–5 µmol/L"),
                .init(name: "Albumin", range: "3.5–5.5 g/dL", si: "35–55 g/L"),
                .init(name: "Total protein", range: "6.0–7.8 g/dL", si: "60–78 g/L"),
                .init(name: "Amylase", range: "25–125 U/L"),
                .init(name: "Lipase", range: "13–60 U/L"),
            ]),
            LabGroup(title: "Lipids, iron, thyroid and cardiac", rows: [
                .init(name: "Cholesterol, total", range: "< 200 mg/dL", si: "< 5.2 mmol/L"),
                .init(name: "LDL cholesterol", range: "< 130 mg/dL", si: "< 3.36 mmol/L"),
                .init(name: "HDL cholesterol", range: "40–60 mg/dL", si: "1.0–1.6 mmol/L"),
                .init(name: "Triglycerides", range: "< 150 mg/dL", si: "< 1.70 mmol/L"),
                .init(name: "Ferritin", range: "M 20–250 ng/mL; F 10–120 ng/mL"),
                .init(name: "Iron", range: "M 65–175 µg/dL; F 50–170 µg/dL"),
                .init(name: "Total iron-binding capacity", range: "250–400 µg/dL"),
                .init(name: "TSH", range: "0.4–4.0 µU/mL"),
                .init(name: "Free T4", range: "0.9–1.7 ng/dL", si: "12.0–21.9 pmol/L"),
                .init(name: "Troponin I", range: "≤ 0.04 ng/mL"),
                .init(name: "BNP", range: "< 100 pg/mL"),
                .init(name: "Creatine kinase", range: "M 25–90 U/L; F 10–70 U/L"),
            ]),
            LabGroup(title: "Arterial blood gas (room air)", rows: [
                .init(name: "pH", range: "7.35–7.45"),
                .init(name: "PCO2", range: "33–45 mm Hg", si: "4.4–5.9 kPa"),
                .init(name: "PO2", range: "75–105 mm Hg", si: "10.0–14.0 kPa"),
            ]),
        ]),
        LabTab(tab: "Hematologic", groups: [
            LabGroup(title: "Complete blood count", rows: [
                .init(name: "Hemoglobin", range: "M 13.5–17.5 g/dL; F 12.0–16.0 g/dL"),
                .init(name: "Hematocrit", range: "M 41–53%; F 36–46%"),
                .init(name: "Leukocyte count", range: "4,500–11,000/mm3"),
                .init(name: "Neutrophils, segmented", range: "54–62%"),
                .init(name: "Lymphocytes", range: "25–33%"),
                .init(name: "Eosinophils", range: "1–3%"),
                .init(name: "Platelet count", range: "150,000–400,000/mm3"),
                .init(name: "Mean corpuscular volume", range: "80–100 µm3"),
                .init(name: "Red cell distribution width", range: "11.5–14.5%"),
                .init(name: "Reticulocyte count", range: "0.5–1.5%"),
            ]),
            LabGroup(title: "Coagulation and inflammation", rows: [
                .init(name: "Prothrombin time", range: "11–15 seconds"),
                .init(name: "INR", range: "0.8–1.2 (therapeutic 2–3)"),
                .init(name: "Partial thromboplastin time (activated)", range: "25–40 seconds"),
                .init(name: "D-dimer", range: "< 250 ng/mL"),
                .init(name: "Fibrinogen", range: "200–400 mg/dL"),
                .init(name: "Erythrocyte sedimentation rate", range: "M 0–15 mm/h; F 0–20 mm/h"),
                .init(name: "C-reactive protein", range: "< 10 mg/L"),
            ]),
        ]),
        LabTab(tab: "CSF and urine", groups: [
            LabGroup(title: "Cerebrospinal fluid", rows: [
                .init(name: "Opening pressure", range: "70–180 mm H2O"),
                .init(name: "Cell count", range: "0–5/mm3 (lymphocytes)"),
                .init(name: "Glucose", range: "40–70 mg/dL (≈ ⅔ of serum)"),
                .init(name: "Protein", range: "< 40 mg/dL"),
            ]),
            LabGroup(title: "Urine", rows: [
                .init(name: "Specific gravity", range: "1.003–1.030"),
                .init(name: "Osmolality", range: "50–1,200 mOsm/kg H2O"),
                .init(name: "Protein, 24-hour", range: "< 150 mg/24 h"),
                .init(name: "Creatinine clearance", range: "M 97–137 mL/min; F 88–128 mL/min"),
                .init(name: "Fractional excretion of sodium", range: "< 1% prerenal; > 2% intrinsic renal"),
            ]),
        ]),
        LabTab(tab: "Vitals and BMI", groups: [
            LabGroup(title: "Adult vital signs", rows: [
                .init(name: "Blood pressure", range: "< 120/80 mm Hg normal"),
                .init(name: "Pulse", range: "60–100/min"),
                .init(name: "Respirations", range: "12–20/min"),
                .init(name: "Temperature", range: "36.5–37.5 C (97.7–99.5 F)"),
            ]),
            LabGroup(title: "Body mass index", rows: [
                .init(name: "Underweight", range: "< 18.5 kg/m2"),
                .init(name: "Normal", range: "18.5–24.9 kg/m2"),
                .init(name: "Overweight", range: "25.0–29.9 kg/m2"),
                .init(name: "Obesity", range: "≥ 30 kg/m2"),
            ]),
        ]),
    ]
}
