package com.wangbxd.snapocr

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import com.wangbxd.snapocr.service.AgentPolicyStore
import com.wangbxd.snapocr.service.AuthManager
import com.wangbxd.snapocr.service.EvalSampleService
import com.wangbxd.snapocr.ui.MainScreen
import com.wangbxd.snapocr.ui.SplashScreen
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private companion object {
        val started = java.util.concurrent.atomic.AtomicBoolean()
    }

    private val pendingOAuthUriState = mutableStateOf<Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (started.compareAndSet(false, true)) {
            java.io.File(cacheDir, "SnapOCRPhotoVersions").deleteRecursively()
        }
        handleIncomingIntent(intent)
        enableEdgeToEdge()
        setContent {
            MaterialTheme {
                var showSplash by remember { mutableStateOf(true) }
                val oauthUri by pendingOAuthUriState
                Box(modifier = Modifier.fillMaxSize()) {
                    MainScreen(
                        oauthCallbackUri = oauthUri,
                        onOAuthHandled = { pendingOAuthUriState.value = null }
                    )
                    AnimatedVisibility(
                        visible = showSplash,
                        exit = fadeOut()
                    ) {
                        SplashScreen(onFinish = { showSplash = false })
                    }
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        val auth = AuthManager(applicationContext)
        val policyStore = AgentPolicyStore.getInstance(applicationContext)
        CoroutineScope(Dispatchers.IO).launch {
            policyStore.refreshIfNeeded(auth)
            EvalSampleService.refreshInviteStatus(auth)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        val data = intent?.data ?: return
        if (data.scheme == "snapocr" && data.host == "auth") {
            pendingOAuthUriState.value = data
        }
    }
}
