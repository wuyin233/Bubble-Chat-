# Bubble Chat · 完整实现计划

> 双向对等泡泡聊天 App。双方地位平等，任意一方随时可上滑发送、随时可从顶部接收掉落泡泡。
> 本文档是落地执行计划：数据模型、接口、工程结构、分阶段任务与验收标准。

---

## 0. 项目目标与约束

**目标**：一款安卓一对一泡泡聊天软件，用物理化气泡交互重构收发体验。

**核心约束（不可违背）**
1. 单一伙伴：同一时间仅与一位用户保持连接。
2. 免重连：首次配对后本地持久化，二次打开直接进聊天。
3. 换人必解绑：解绑清空本地 + 关闭通道，再重新配对。
4. 双向对等：双方均可随时发送与接收，界面同构。
5. 动画 60fps，陀螺仪驱动历史泡泡漂移。

**交付物**：可安装 APK + 后端服务 + 源码 + 使用说明。

---

## 1. 技术栈（最终确认）

| 层 | 选型 |
|----|------|
| 客户端 | Flutter 3.x（Dart） |
| 状态管理 | Riverpod |
| 本地持久化 | DataStore（channel_id / peer / 历史泡泡） |
| 实时通信（小规模） | Cloud Firestore 实时监听 + FCM 离线推送 |
| 实时通信（规模化备选） | 自建 Node.js + ws WebSocket |
| 配对 | 服务端 token + 二维码 deeplink |
| 扫码 | mobile_scanner |
| 生成二维码 | qr_flutter |
| 传感器 | sensors_plus（accelerometer） |
| 渲染 | CustomPainter + 自写轻量物理 |
| 加密 | cryptography（AES-GCM，可选 E2E） |
| 后端（自建时） | Node.js + express + ws + Redis/SQLite |

---

## 2. 数据模型设计

### 2.1 服务端

**Channel（配对通道）**
```
channel_id      string (uuid)        主键
peer_a          { user_id, device_id }
peer_b          { user_id, device_id }
pairing_code    string (6位)         仅配对阶段使用，一次性、5分钟过期
status          enum: active | closed
created_at      timestamp
closed_at       timestamp?
```

**Message（仅中转，不长期留存）**
```
message_id      string (uuid)
channel_id      string
sender_user_id  string
payload         bytes (AES-GCM 密文)
timestamp       int64
```
> 服务器收到即转发给对端，转发后立即删除。Firestore 方案：写入 `messages/{channel_id}` 子集合，客户端收到后由发送方/双方触发删除，或设 TTL。

### 2.2 客户端本地（DataStore）

```
pairing_state   enum: unpaired | paired
channel_id      string?
peer            { user_id, display_name }?
device_id       string              本机唯一标识（首次生成）
history_bubbles [{ message_id, text, timestamp, pos_x, pos_y, phase, read }]
```

> 解绑时清空 channel_id / peer / history_bubbles，pairing_state 回到 unpaired。

---

## 3. 接口设计

### 3.1 自建后端 REST + WS

| 方法 | 路径 | 说明 |
|------|------|------|
| POST | `/pair/create` | 生成配对码 + QR deeplink，返回 `{ pairing_code, qr_data, expires_at }` |
| POST | `/pair/join` | body `{ pairing_code }`，校验后建通道，返回 `{ channel_id, peer_info }` |
| POST | `/pair/unbind` | body `{ channel_id }`，关闭通道，通知对端 |
| GET | `/ws/{channel_id}` | WebSocket，双向消息流；服务端转发后删除 |

**消息帧格式（WS / Firestore 文档）**
```json
{
  "type": "message",
  "message_id": "uuid",
  "sender_user_id": "...",
  "payload": "base64密文",
  "timestamp": 1700000000000
}
```
**控制帧**
```json
{ "type": "unbind_notify" }
{ "type": "ack", "message_id": "..." }
```

### 3.2 Firestore 方案（免自建）
```
channels/{channel_id}            文档：peer_a, peer_b, status
channels/{channel_id}/msgs       子集合：消息文档，TTL 删除
```
客户端监听 `msgs` 子集合的 `onSnapshot`，收到后本地处理 + 删除该文档。

---

## 4. 工程结构

### 4.1 客户端（Flutter）
```
lib/
  main.dart
  app.dart
  core/
    constants.dart          deeplink scheme、阈值常量
    theme.dart              深浅色主题、泡泡色彩
    router.dart             路由（配对页 / 聊天页 / 设置页）
  data/
    models/
      channel.dart
      message.dart
      peer.dart
      bubble_state.dart     单个泡泡的物理状态
    local/
      local_store.dart      DataStore 封装：配对状态/peer
      history_store.dart    历史泡泡持久化
    remote/
      pairing_api.dart      配对接口
      message_channel.dart  WS/Firestore 抽象（收发）
      crypto.dart           AES-GCM 加解密
  features/
    pairing/
      pairing_controller.dart
      create_pair_page.dart 生成 QR + 配对码
      join_pair_page.dart   扫码 / 输码
    chat/
      chat_controller.dart   状态中枢：收发、泡泡生命周期
      chat_page.dart        主画布（全屏 CustomPaint + 手势层）
      bubble_input.dart     底部输入气泡
      bubble_painter.dart   CustomPainter 绘制所有泡泡
      physics/
        gravity.dart        接收掉落：重力 + 弹性碰撞
        spring.dart         历史泡泡漂移：弹簧 + 阻尼
        trajectory.dart     发送上飞：沿手指速度向量
      sensors/
        tilt_sensor.dart    加速度计 + 低通滤波 + 死区
    settings/
      settings_page.dart
      unbind_controller.dart
  shared/
    widgets/
    utils/
```

### 4.2 后端（自建 Node.js）
```
server/
  index.js
  routes/pair.js            create / join / unbind
  ws/channel.js             WebSocket 转发 + 删除
  store/
    tokens.js               配对 token（Redis 或内存 Map + 过期）
    channels.js             活跃通道表
  config.js
```

---

## 5. 分阶段实现计划

> 每阶段结束须满足验收标准方可进入下一阶段。阶段间有依赖，但相邻阶段的子任务可部分并行。

### 阶段 0 · 技术原型验证（Spike）

**目标**：在空 Flutter 工程里验证三大动画手感，确认方案可行后再正式开工。这是全项目风险最高阶段。

**任务**
- 0.1 新建空工程，引入 sensors_plus
- 0.2 写一个全屏 CustomPainter，画一个可形变泡泡（ellipse，可调 rx/ry 模拟挤压）
- 0.3 实现发送手势：GestureDetector 捕获按住 + 上滑，泡泡沿手指速度向量飞向顶端，缩放+淡出消失
- 0.4 实现接收掉落：手动触发一个泡泡从顶部以重力 g 下落，落地 squash & stretch 弹跳停住
- 0.5 实现陀螺仪：3~5 个小泡泡在底部，加速度计低通滤波后驱动水平漂移，回正阻尼弹回
- 0.6 帧率验证：Performance Overlay 确认稳定 60fps

**验收**
- 手动触发能让泡泡上飞与下落，手感自然
- 手机左右倾斜，底部小泡泡如液体中漂浮，静止时不抖
- 帧率达标

### 阶段 1 · 工程骨架与配对

**目标**：搭好工程结构，完成配对闭环（建码/扫码/输码/建通道/持久化/二次直进/解绑）。

**任务**
- 1.1 按 §4.1 创建工程目录结构，引入 Riverpod / DataStore / qr_flutter / mobile_scanner
- 1.2 实现 `local_store.dart`：device_id 首次生成、pairing_state、channel_id、peer 读写
- 1.3 搭后端配对接口（或 Firestore channels 集合）：create / join / unbind
- 1.4 `create_pair_page`：调 create 接口 → 显示二维码（deeplink `bubblechat://pair?code=XXXXXX`）+ 配对码
- 1.5 `join_pair_page`：扫码或手动输码 → 调 join → 拿到 channel_id + peer → 本地持久化
- 1.6 路由逻辑：App 启动读 pairing_state，paired 直接进聊天页，unpaired 进配对页
- 1.7 `unbind_controller`：调 unbind 接口 → 清空本地 → 回配对页；对端收到 unbind_notify 同样清空

**验收**
- 两台手机扫码配对成功，双方都进入聊天页（此时用普通文本列表占位显示消息即可）
- 杀进程重开，直接进聊天页，无需再配对
- 任一方解绑，双方都回到配对页，可各自重新配对新人

### 阶段 2 · 双向消息通信

**目标**：在配对通道上实现双向收发，双方都能发都能收（先用普通 UI 占位，下阶段再换泡泡）。

**任务**
- 2.1 实现 `message_channel.dart`：封装 WS 连接 / Firestore onSnapshot，暴露 send() 与 onMessage 流
- 2.2 实现 `crypto.dart`：AES-GCM 加解密，密钥由双方 channel 派生或配对时协商
- 2.3 `chat_controller.dart`：管理发送队列、接收流、ack、断线重连
- 2.4 双向验证：A 发 B 收、B 发 A 收，消息含 sender 标识区分方向
- 2.5 离线推送：FCM 接入，App 在后台时收到推送唤起

**验收**
- 双方互发消息，能正确收到对方消息且区分发送者
- 网络断开重连后消息不丢（ack 机制）
- App 后台时对方发消息能收到推送

### 阶段 3 · 泡泡交互核心（发送侧）

**目标**：把占位 UI 换成泡泡画布，完成发送动画。

**任务**
- 3.1 `chat_page.dart`：全屏 CustomPaint + 透明手势层，移除传统输入框
- 3.2 `bubble_input.dart`：底部输入气泡，随文字增大，磨砂玻璃质感
- 3.3 发送手势：按住气泡 → 上滑超过阈值 → 触发发送
- 3.4 `physics/trajectory.dart`：泡泡沿手指释放时的速度向量飞向顶端，过程中缩放+淡出+拖尾
- 3.5 发送成功后消息写入 history_store 并缩为小泡泡归入底部群（下阶段完善）

**验收**
- 输入文字后上滑，泡泡丝滑飞向顶端消失
- 手指速度影响飞行轨迹，手感跟手
- 发送同时消息经通道到达对端（对端暂用占位显示）

### 阶段 4 · 泡泡交互核心（接收侧）

**目标**：完成接收掉落动画，至此双向泡泡收发闭环。

**任务**
- 4.1 `physics/gravity.dart`：新消息到达 → 顶部生成泡泡 → 重力 g 下落
- 4.2 落地碰撞：到达中部时 squash & stretch 形变回弹停住
- 4.3 接收泡泡停住后展示文字，可读
- 4.4 读过后缩为小泡泡，加入底部历史群（位置由弹簧分配）
- 4.5 双向同时收发：A 上滑发送的同时，B 上滑发送，双方互不干扰

**验收**
- 收到对方消息，泡泡从顶部掉落并弹跳停住，动画流畅
- 双方同时发送互不影响
- 已读消息正确归入底部历史泡泡群

### 阶段 5 · 陀螺仪历史泡泡群

**目标**：底部历史小泡泡随手机倾斜漂移，点按可展开原文。

**任务**
- 5.1 `sensors/tilt_sensor.dart`：加速度计采样（~50Hz）→ 低通滤波 α≈0.8 → 死区过滤 → 输出 tiltX
- 5.2 `physics/spring.dart`：每个历史泡泡独立弹簧追踪 `目标偏移(tiltX) + 自身漂浮相位`
- 5.3 泡泡数量上限 30，超出最旧的淡出移除
- 5.4 小泡泡点击：放大展开显示完整消息内容，再点收缩回去
- 5.5 历史泡泡持久化位置，重开 App 恢复

**验收**
- 手机左右倾斜，底部泡泡群如液体中气泡漂移，回正阻尼弹回
- 静止时泡泡不抖动
- 点击小泡泡能展开全文
- 泡泡超 30 个自动淘汰最旧

### 阶段 6 · 打磨与增强

**目标**：视觉、性能、健壮性达到可发布水准。

**任务**
- 6.1 视觉：磨砂玻璃质感、深浅色主题切换、泡泡色彩个性化
- 6.2 动效曲线精调：弹簧 stiffness/damping 参数调优，Material Motion 对齐
- 6.3 异常处理：网络断开提示、对端解绑通知、传感器不可用降级（固定漂浮动画）
- 6.4 性能：离屏泡泡不渲染、传感器节流、帧率监控
- 6.5 加密增强：端到端密钥协商（可选）
- 6.6 边界：空消息禁止发送、超长消息截断、重复消息去重

**验收**
- 无崩溃，动画全程丝滑
- 弱网/断网/传感器缺失等异常场景均有合理降级

### 阶段 7 · 发布准备

**任务**
- 7.1 应用图标 / 启动页 / 应用名 Bubble Chat
- 7.2 AndroidManifest 权限：相机、网络、通知、传感器
- 7.3 签名打包 release APK
- 7.4 内测分发 + 使用说明（配对、发送、解绑）
- 7.5 crashlytics 接入（可选）

**验收**
- 新用户独立完成配对与聊天，无引导也能上手

---

## 6. 阶段依赖与并行策略

```
阶段0(原型) ──► 阶段1(配对) ──► 阶段2(通信) ──► 阶段3(发送动画)
                                                    │
                                                    ▼
                                              阶段4(接收动画) ──► 阶段5(陀螺仪) ──► 阶段6(打磨) ──► 阶段7(发布)
```

- 阶段 0 必须先行且独立，验证手感不过关则回头改方案，不污染正式工程。
- 阶段 1 后端配对接口 与 客户端配对页 可两端并行开发。
- 阶段 3（发送动画）与阶段 4（接收动画）可由同一人顺序做，或两人各负责一侧并行，但共享 `chat_controller` 与 `bubble_painter`，需约定接口。
- 阶段 5 依赖阶段 3、4 完成（历史泡泡来自收发归档）。

---

## 7. 关键风险复查

| 风险 | 阶段 | 对策 |
|------|------|------|
| 动画手感不达标 | 0 | 阶段 0 先验证，不过关不进正式开发 |
| 历史泡泡过多卡顿 | 5 | 上限 30 个，离屏不渲染，超出淡出 |
| 陀螺仪抖动 | 5 | 低通滤波 + 死区，静止不漂 |
| 双向同时收发冲突 | 4 | 每条消息独立物理实例，互不共享状态 |
| 后端成本 | 2 | 小规模 Firestore 免费额度，规模化迁自建 WS |
| 配对码撞库 | 1 | 6 位码 5 分钟过期 + 一次性，扫码优先 |
| 解绑历史泄露 | 1 | 解绑强制清本地库，服务器不留正文 |
| 传感器不可用 | 6 | 降级固定漂浮动画 |

---

## 8. 立即可执行的第一步

进入**阶段 0**：创建一个 Flutter 空工程，跑通"上滑发送 + 掉落弹跳 + 陀螺仪漂移"三合一原型。
确认手感后，按本计划逐阶段推进。

> 准备好就说一声，我直接开始写阶段 0 的原型代码。
