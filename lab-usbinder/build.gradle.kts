plugins {
    id("com.android.application")
}

android {
    namespace = "app.dsh.lab.usbinder"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.dsh.lab.usbinder"
        minSdk = 26
        // targetSdk 28：与本仓库主 App 一致，sideload 场景下豁免 W^X，
        // 才允许从 filesDir exec 自带的可执行文件。
        targetSdk = 28
        versionCode = 1
        versionName = "0.1"
        ndk { abiFilters += listOf("arm64-v8a") }
    }
    buildTypes {
        debug { isMinifyEnabled = false }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    lint {
        // targetSdk 28 是刻意决策（sideload 豁免 W^X），App 模块同样关闭了 lint 阻断；
        // 否则 release 打包时 :lab-usbinder:lintVitalRelease 会以 ExpiredTargetSdkVersion 失败。
        abortOnError = false
    }
}
