package io.github.ccch1mneyyy.dsh_app.runtime

import java.io.File
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Rows DS Pro adds to the `dsh web` overlay at launch.
 *
 * The rootfs image comes from upstream DSH Go; app-side additions live here so
 * they survive a runtime update and do not require repacking the 160 MB image.
 * Every write is idempotent: a row already present is left alone.
 */
object RuntimeOverlay {
    private const val WEB_PATCH = "etc/dsh-app/dsh-web.patch.yml"

    /**
     * DSH 官方「聊天模式」（@deepseek-ai/dsh-web-app 0.3 的 presets/chat.patch.yml）：
     * 会思考、联网搜索，不读写工作区、不运行命令。0.2.2 运行时没有
     * dsh-latest-reminder，因此只省掉这一行，其余按官方配置。
     */
    private val chatPreset = """
- insert:
    - id: preset-chat
      name: '@deepseek-ai/dsh-agent-preset'
      config:
        id: chat
        order: 2
        plugins:
          - id: persona
            name: '@deepseek-ai/dsh-persona'
            config:
              prefix: 该助手为DeepSeek，由深度求索公司创造。
              complete: true
              includeRuntimeContext: false
          - id: tool-web
            name: '@deepseek-ai/dsh-tool-web'
            config:
              fetch: true
              searchTimeoutMs: 60000
          - id: compaction
            name: cordis:group
            group: true
            isolate:
              compaction: true
            config:
              - id: compaction-basic
                name: '@deepseek-ai/dsh-compaction-basic'
              - id: command-compact
                name: '@deepseek-ai/dsh-command-compact'
""".trimIndent()

    /**
     * Adds the chat preset when it is missing. This is a convenience row, not a
     * launch requirement: an unwritable or half-written rootfs must still boot,
     * so every failure is logged and swallowed. The write goes through a
     * temporary file in the same directory and an atomic rename; an interrupted
     * write leaves the original YAML parseable and the next launch retries.
     */
    fun ensureChatPreset(rootfs: File, log: (String) -> Unit = {}) {
        val result = runCatching {
            val file = File(rootfs, WEB_PATCH)
            if (!file.isFile) return
            val text = file.readText()
            if (Regex("(?m)^\\s*- id: preset-chat\\s*$").containsMatchIn(text)) return
            val temporary = File(file.parentFile, "${file.name}.${android.os.Process.myPid()}.tmp")
            try {
                temporary.writeText((if (text.endsWith("\n")) "" else "\n") + chatPreset + "\n")
                try {
                    Files.move(
                        temporary.toPath(),
                        file.toPath(),
                        StandardCopyOption.REPLACE_EXISTING,
                        StandardCopyOption.ATOMIC_MOVE,
                    )
                } catch (_: AtomicMoveNotSupportedException) {
                    Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
                }
            } finally {
                temporary.delete()
            }
        }
        result.exceptionOrNull()?.let {
            log("[dsh-app] runtime overlay skipped: ${it.message ?: it.javaClass.simpleName}")
        }
    }
}
