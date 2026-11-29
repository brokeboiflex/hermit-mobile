extension TranslationCatalog {
    /// Why a pairing ended where the exchange's own words don't say
    /// (`Strings.PairingFailures`, `PairingFailure`), in each language,
    /// under `native.pairingFailure.` keys: a connection the phone couldn't
    /// keep, and the three ways a code's HTTPS address can't be reached.
    static let pairingFailureSources: [String: [String: String]] = [
        "en": [
            "native.pairingFailure.notSaved": "The computer accepted this phone, but the phone couldn’t save the connection (Keychain error ${code}). Remove this phone on the computer, then pair again.",
            "native.pairingFailure.insecure": "This phone couldn’t make a secure connection to ${host} (TLS error ${code}). Its certificate must be one the phone trusts and must name that address.",
            "native.pairingFailure.notFound": "This phone can’t find ${host}. Check that the phone is on the same private network as the computer.",
            "native.pairingFailure.noAnswer": "Nothing answered at ${host}. Check that the computer is on and that this address is being served.",
        ],
        "ru": [
            "native.pairingFailure.notSaved": "Компьютер принял этот телефон, но телефон не смог сохранить подключение (ошибка Связки ключей ${code}). Удалите этот телефон на компьютере и выполните сопряжение снова.",
            "native.pairingFailure.insecure": "Телефон не смог установить защищённое соединение с ${host} (ошибка TLS ${code}). Сертификат должен быть доверенным для телефона и выдан на этот адрес.",
            "native.pairingFailure.notFound": "Телефон не может найти ${host}. Проверьте, что телефон находится в той же частной сети, что и компьютер.",
            "native.pairingFailure.noAnswer": "По адресу ${host} никто не ответил. Проверьте, что компьютер включён и что этот адрес обслуживается.",
        ],
        "pl": [
            "native.pairingFailure.notSaved": "Komputer zaakceptował ten telefon, ale telefon nie mógł zapisać połączenia (błąd pęku kluczy ${code}). Usuń ten telefon na komputerze, a potem sparuj go ponownie.",
            "native.pairingFailure.insecure": "Ten telefon nie mógł nawiązać bezpiecznego połączenia z ${host} (błąd TLS ${code}). Certyfikat musi być zaufany przez telefon i wystawiony na ten adres.",
            "native.pairingFailure.notFound": "Ten telefon nie może znaleźć ${host}. Sprawdź, czy telefon jest w tej samej sieci prywatnej co komputer.",
            "native.pairingFailure.noAnswer": "Pod adresem ${host} nic nie odpowiada. Sprawdź, czy komputer jest włączony i czy ten adres jest obsługiwany.",
        ],
        "es": [
            "native.pairingFailure.notSaved": "El ordenador aceptó este teléfono, pero el teléfono no pudo guardar la conexión (error del llavero ${code}). Elimina este teléfono en el ordenador y vuelve a enlazarlo.",
            "native.pairingFailure.insecure": "Este teléfono no pudo establecer una conexión segura con ${host} (error TLS ${code}). Su certificado debe ser de confianza para el teléfono y nombrar esa dirección.",
            "native.pairingFailure.notFound": "Este teléfono no encuentra ${host}. Comprueba que el teléfono está en la misma red privada que el ordenador.",
            "native.pairingFailure.noAnswer": "Nadie respondió en ${host}. Comprueba que el ordenador está encendido y que esa dirección está atendida.",
        ],
        "it": [
            "native.pairingFailure.notSaved": "Il computer ha accettato questo telefono, ma il telefono non è riuscito a salvare la connessione (errore del portachiavi ${code}). Rimuovi questo telefono sul computer, poi abbinalo di nuovo.",
            "native.pairingFailure.insecure": "Questo telefono non è riuscito a stabilire una connessione sicura con ${host} (errore TLS ${code}). Il certificato deve essere attendibile per il telefono e riportare quell’indirizzo.",
            "native.pairingFailure.notFound": "Questo telefono non trova ${host}. Controlla che il telefono sia sulla stessa rete privata del computer.",
            "native.pairingFailure.noAnswer": "Nessuna risposta da ${host}. Controlla che il computer sia acceso e che quell’indirizzo sia servito.",
        ],
        "pt": [
            "native.pairingFailure.notSaved": "O computador aceitou este telefone, mas o telefone não conseguiu salvar a conexão (erro das Chaves ${code}). Remova este telefone no computador e emparelhe de novo.",
            "native.pairingFailure.insecure": "Este telefone não conseguiu fazer uma conexão segura com ${host} (erro TLS ${code}). O certificado precisa ser confiável para o telefone e indicar esse endereço.",
            "native.pairingFailure.notFound": "Este telefone não encontra ${host}. Verifique se o telefone está na mesma rede privada que o computador.",
            "native.pairingFailure.noAnswer": "Ninguém respondeu em ${host}. Verifique se o computador está ligado e se esse endereço está sendo atendido.",
        ],
        "ca": [
            "native.pairingFailure.notSaved": "L’ordinador ha acceptat aquest telèfon, però el telèfon no ha pogut desar la connexió (error del clauer ${code}). Elimina aquest telèfon a l’ordinador i torna’l a enllaçar.",
            "native.pairingFailure.insecure": "Aquest telèfon no ha pogut establir una connexió segura amb ${host} (error TLS ${code}). El certificat ha de ser de confiança per al telèfon i ha d’indicar aquesta adreça.",
            "native.pairingFailure.notFound": "Aquest telèfon no troba ${host}. Comprova que el telèfon és a la mateixa xarxa privada que l’ordinador.",
            "native.pairingFailure.noAnswer": "No ha respost ningú a ${host}. Comprova que l’ordinador és encès i que aquesta adreça s’està servint.",
        ],
        "zh-Hans": [
            "native.pairingFailure.notSaved": "电脑已接受这部手机，但手机无法保存连接（钥匙串错误 ${code}）。请在电脑上移除这部手机，然后重新配对。",
            "native.pairingFailure.insecure": "这部手机无法与 ${host} 建立安全连接（TLS 错误 ${code}）。其证书必须受手机信任，并且是为该地址签发的。",
            "native.pairingFailure.notFound": "这部手机找不到 ${host}。请确认手机与电脑在同一个专用网络中。",
            "native.pairingFailure.noAnswer": "${host} 没有应答。请确认电脑已开机，并且该地址正在提供服务。",
        ],
        "zh-Hant": [
            "native.pairingFailure.notSaved": "電腦已接受這支手機，但手機無法儲存連線（鑰匙圈錯誤 ${code}）。請在電腦上移除這支手機，然後重新配對。",
            "native.pairingFailure.insecure": "這支手機無法與 ${host} 建立安全連線（TLS 錯誤 ${code}）。其憑證必須受手機信任，並且是為該位址簽發的。",
            "native.pairingFailure.notFound": "這支手機找不到 ${host}。請確認手機與電腦在同一個私人網路中。",
            "native.pairingFailure.noAnswer": "${host} 沒有回應。請確認電腦已開機，並且該位址正在提供服務。",
        ],
        "ja": [
            "native.pairingFailure.notSaved": "コンピューターはこのスマートフォンを受け入れましたが、スマートフォンが接続を保存できませんでした（キーチェーンエラー ${code}）。コンピューター側でこのスマートフォンを削除してから、もう一度ペアリングしてください。",
            "native.pairingFailure.insecure": "このスマートフォンは ${host} と安全な接続を確立できませんでした（TLS エラー ${code}）。証明書はスマートフォンが信頼するもので、そのアドレス宛てである必要があります。",
            "native.pairingFailure.notFound": "このスマートフォンは ${host} を見つけられません。スマートフォンがコンピューターと同じプライベートネットワークにあることを確認してください。",
            "native.pairingFailure.noAnswer": "${host} から応答がありません。コンピューターの電源が入っていて、このアドレスが提供されていることを確認してください。",
        ],
    ]
}
