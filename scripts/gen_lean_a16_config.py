#!/usr/bin/env python3
"""Generate configs/a16-lean.config from zenbook-a16-linux/kernel/stable/config + required.config.
Keeps all 29 hardware driver lines from required.config and all Qualcomm/A16/USB/BT/Wi-Fi/Audio/
Display/Camera/Android-networking symbols while dropping DEBUG_INFO_DWARF5/BTF, UBSAN, and
unrelated non-Qualcomm ARM64 SoCs.
"""
import re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STABLE_CFG = ROOT / 'upstream/zenbook-a16-linux/kernel/stable/config'
REQ_CFG = ROOT / 'upstream/zenbook-a16-linux/kernel/stable/required.config'
OUT_CFG = ROOT / 'configs/a16-lean.config'

KEEP_PAT = re.compile(
    r'^CONFIG_('
    r'ARCH_QCOM|QCOM|GLYMUR|X1E|SM8[567]50|SC_.*GLYMUR|'
    r'EC_ASUS|HID_ASUS|HID_MULTITOUCH|I2C_HID|'
    r'ATH12K|BT_QCA|BT_HCIUART|BT_RFCOMM|BT_BNEP|BT_HIDP|CFG80211|MAC80211|RFKILL|'
    r'DRM_MSM|DRM_SIMPLEDRM|DRM_DISPLAY_DP|DRM_DP_AUX|DRM_PANEL_EDP|DRM_DISPLAY_HELPER|'
    r'SND_SOC_QCOM|SND_SOC_QDSP6|SND_SOC_WSA884|SND_SOC_WCD9378|SND_SOC_LPASS|SND_SOC_SDCA|'
    r'SND_SOC_X1E|SOUNDWIRE|SLIMBUS|SND_USB_AUDIO|'
    r'TYPEC|UCSI|POWER_SEQUENCING|SPMI|PMIC_GLINK|RPMSG|QRTR|MHI|REMOTEPROC|'
    r'INTERCONNECT_QCOM|PHY_QCOM|PINCTRL_QCOM|PINCTRL_GLYMUR|PINCTRL_SM8|CLK_QCOM|CLK_GLYMUR|'
    r'PCIE_QCOM|PCI_QCOM|NVME|BLK_DEV_NVME|'
    r'VIDEO_QCOM|VIDEO_HM1092|VIDEO_OV02C10|V4L2_FLASH_LED_CLASS|LEDS_CLASS_FLASH|LEDS_QCOM|'
    r'MFD_QCOM|REGULATOR_QCOM|PWM_QCOM|RTC_DRV_QCOM|NVMEM_QCOM|'
    r'ARM_QCOM_CPUFREQ|CPU_FREQ_GOV_SCHEDUTIL|CPU_FREQ_DEFAULT_GOV_SCHEDUTIL|'
    r'I2C_QCOM|SPI_QCOM|SERIAL_MSM|'
    r'USB_NET_DRIVERS|USB_USBNET|USB_RTL8152|USB_NET_AX88179_178A|USB_NET_CDCETHER|'
    r'USB_NET_CDC_NCM|USB_NET_RNDIS_HOST|'
    r'NETFILTER|NF_TABLES|NF_CONNTRACK|IP_NF_IPTABLES|IP6_NF_IPTABLES|NETFILTER_XT_|'
    r'TUN|VETH|BRIDGE|IPV6|'
    r'QCOM_TSENS|QCOM_GPI_DMA|QCOM_CRYPTO_CORE|QCOMTEE|'
    r'INPUT_UINPUT|UHID|REGMAP'
    r').*=[ym]$'
)

SKIP_KEYS = {
    'CONFIG_DEBUG_INFO_BTF',
    'CONFIG_DEBUG_INFO_BTF_MODULES',
    'CONFIG_DEBUG_INFO_DWARF5',
    'CONFIG_DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT',
    'CONFIG_UBSAN',
}

DISABLE_LIST = [
    'ARCH_SUNXI', 'ARCH_APPLE', 'ARCH_BCM', 'ARCH_EXYNOS', 'ARCH_K3', 'ARCH_HISI',
    'ARCH_MEDIATEK', 'ARCH_MESON', 'ARCH_MVEBU', 'ARCH_NXP', 'ARCH_LAYERSCAPE',
    'ARCH_MXC', 'ARCH_RENESAS', 'ARCH_ROCKCHIP', 'ARCH_TEGRA', 'ARCH_THUNDER',
    'ARCH_THUNDER2', 'ARCH_VEXPRESS', 'ARCH_XGENE', 'ARCH_ZYNQMP', 'ARCH_SPRD',
    'ARCH_SOPHGO', 'ARCH_CIX', 'ARCH_AIROHA', 'ARCH_THEAD', 'ARCH_REALTEK',
    'ARCH_STM32', 'ARCH_UNIPHIER', 'ARCH_VISCONTI', 'ARCH_SEATTLE', 'ARCH_SYNQUACER',
    'ARCH_BERLIN', 'ARCH_LG1K', 'ARCH_KEEMBAY', 'ARCH_ACTIONS', 'ARCH_ALPINE',
    'ARCH_MA35', 'ARCH_NPCM', 'ARCH_INTEL_SOCFPGA', 'ARCH_S32',
    'DRM_NOUVEAU', 'DRM_AMDGPU', 'DRM_RADEON', 'DRM_PANFROST', 'DRM_PANTHOR',
    'DRM_ETNAVIV', 'DRM_LIMA', 'DRM_VC4', 'DRM_V3D', 'DRM_TEGRA', 'DRM_EXYNOS',
    'DRM_MEDIATEK', 'DRM_ROCKCHIP', 'DRM_SUN4I', 'DRM_MESON', 'DRM_IMX',
    'DRM_RCAR_DU', 'DRM_TIDSS', 'DRM_HISI_HIBMC',
    'DEBUG_INFO_DWARF5', 'DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT',
    'DEBUG_INFO_BTF', 'DEBUG_INFO_BTF_MODULES', 'UBSAN',
    'SOUND_OSS_CORE', 'SND_HDA_INTEL', 'SND_SOF_PCI',
    'KVM', # Keep lean unless needed; avoids extra hypervisor compile overhead
]

def main():
    lines = ['# Auto-generated lean A16 config fragment (from stable/config + required.config)']
    kept = {}

    # 1. All A16/Qualcomm/netfilter/USB-net matches from stable/config
    for raw in STABLE_CFG.read_text().splitlines():
        if KEEP_PAT.match(raw):
            k = raw.split('=', 1)[0]
            if k not in SKIP_KEYS:
                kept[k] = raw

    # 2. Force all 29 hardware entries from required.config (skip BTF*)
    for raw in REQ_CFG.read_text().splitlines():
        raw = raw.strip()
        if not raw or raw.startswith('#'):
            continue
        k = raw.split('=', 1)[0]
        if k in SKIP_KEYS:
            continue
        kept[k] = raw

    lines.append(f'# Kept {len(kept)} A16/Qualcomm/networking symbols')
    for k in sorted(kept):
        lines.append(kept[k])

    lines.append('')
    lines.append('# --- Speed-run: disable debug info, UBSAN, and non-Qualcomm SoCs ---')
    lines.append('CONFIG_DEBUG_INFO_NONE=y')
    lines.append('CONFIG_SCHEDUTIL=y')
    lines.append('CONFIG_CPU_FREQ_DEFAULT_GOV_SCHEDUTIL=y')
    lines.append('CONFIG_HID_ASUS=m')
    lines.append('CONFIG_I2C_HID_OF=m')
    lines.append('CONFIG_ATH12K=m')
    lines.append('CONFIG_BT_QCA=m')
    lines.append('CONFIG_BT_HCIUART=m')
    lines.append('CONFIG_BT_HCIUART_QCA=y')
    lines.append('CONFIG_DRM_MSM=m')
    lines.append('CONFIG_NET_SCH_INGRESS=y')
    for sym in DISABLE_LIST:
        lines.append(f'# CONFIG_{sym} is not set')

    OUT_CFG.write_text('\n'.join(lines) + '\n')
    print(f'Wrote {OUT_CFG} ({len(kept)} kept A16 symbols, {len(DISABLE_LIST)} disabled)')

if __name__ == '__main__':
    main()
