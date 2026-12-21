# 全能签自签包（UDID 个人证书）

证书：iPhone Distribution: Winnie Schmidt (G3HA54Y3TW)
p12 密码：1
Bundle ID（两个 IPA 都已改成这个）：com.ig3sq.cjwb
绑定的手机 UDID：00008160-001848903C980036（只此一台能装）
描述文件到期：2027-12-17 05:45:32
App Groups：group.eudnwkd.top、group.zissubss.top
get-task-allow=false（免开发者模式）

## 文件
- cert-winnie.p12           证书私钥（密码 1）
- cert-winnie.mobileprovision  描述文件
- WQFiles-udid-unsigned.ipa  WQ Files v0.9.80（未签名，Bundle 已改 com.ig3sq.cjwb）→ 无感采集用
- ChatApp-udid-unsigned.ipa  TatoTalk 1.0.8（未签名，Bundle 已改 com.ig3sq.cjwb）→ 聊天用
- 注意：两个 IPA 同 Bundle ID，同一台手机只能装一个（装 WQFiles 就会顶掉 TatoTalk）；TatoTalk 也可继续用 Yonsei 已签名版（不同 Bundle ID，可与 WQFiles 并存）。

## 全能签操作
1. 把本 zip 解压到手机「文件」；
2. 打开全能签 → 证书管理/导入证书 → 选 cert-winnie.p12，密码 `1`；再导入 cert-winnie.mobileprovision；
3. 导入要签的 IPA（先签 WQFiles-udid-unsigned.ipa）；
4. 选择刚导入的证书「Winnie Schmidt / iPhone Distribution: Winnie Schmidt (G3HA54Y3TW)」进行签名；
5. 签名完成后安装；若提示未受信任，去 设置 → 通用 → VPN与设备管理 → 信任 Winnie Schmidt (G3HA54Y3TW)。

## 签完 WQ Files 后
打开 → Log 顶部应显示 App Group（group.eudnwkd.top 或 group.zissubss.top）→ Settings → Troubleshooting → Access Route 选 Automatic / worse_query → 看 Photos、Media、Library、App Data 能不能打开。

## 在线下载地址（手机浏览器直接下到「文件」再用全能签打开）
- http://103.73.161.131/ipas/WQFiles-udid-unsigned.ipa
- http://103.73.161.131/ipas/ChatApp-udid-unsigned.ipa
- http://103.73.161.131/ipas/cert-winnie.p12
- http://103.73.161.131/ipas/cert-winnie.mobileprovision
- http://103.73.161.131/ipas/WQFiles-udid-pre-signed.ipa （人家用 zsign 已签好的版本，也可直接导入全能签安装试试）
