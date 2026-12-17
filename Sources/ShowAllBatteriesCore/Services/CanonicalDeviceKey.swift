import Foundation

public enum DeviceKeyNormalizer {
    public static func canonicalDeviceKey(for device: DeviceInfo) -> String {
        let clean = device.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.contains("deathadder v4 pro") { return "razer_deathadder_v4_pro" }
        if clean.contains("deathadder v3 pro") { return "razer_deathadder_v3_pro" }
        if clean.contains("viper v3 pro") { return "razer_viper_v3_pro" }
        if clean.contains("viper v2 pro") { return "razer_viper_v2_pro" }
        if clean.contains("basilisk v3 pro") { return "razer_basilisk_v3_pro" }
        if clean.contains("mx master 4") { return "logi_mx_master_4" }
        if clean.contains("mx master 3s") { return "logi_mx_master_3s" }
        if clean.contains("mx anywhere 3s") { return "logi_mx_anywhere_3s" }
        if clean.contains("q11 ultra") { return "keychron_q11_ultra_8k" }
        if clean.contains("airpods max") { return "apple_airpods_max" }
        return device.id.lowercased()
    }
}
