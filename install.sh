#!/bin/bash
apt update
apt install qrencode curl jq -y

# Включаем bbr
bbr=$(sysctl -a | grep net.ipv4.tcp_congestion_control)
if [ "$bbr" = "net.ipv4.tcp_congestion_control = bbr" ]; then
    echo "bbr уже включен"
else
    echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    sysctl -p
    echo "bbr включен"
fi

# Устанавливаем ядро Xray
bash -c "$(curl -4 -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install

# Генерируем ОБЩИЕ ключи
[ -f /usr/local/etc/xray/.keys ] && rm /usr/local/etc/xray/.keys
touch /usr/local/etc/xray/.keys
echo "shortsid: $(openssl rand -hex 8)" >> /usr/local/etc/xray/.keys
echo "uuid: $(xray uuid)" >> /usr/local/etc/xray/.keys
xray x25519 >> /usr/local/etc/xray/.keys

# ✅ ПРАВИЛЬНЫЙ парсинг: xray x25519 выводит PrivateKey и Password (не Public key!)
export uuid=$(awk -F': ' '/uuid/ {print $2}' /usr/local/etc/xray/.keys)
export privatkey=$(awk -F': ' '/PrivateKey/ {print $2}' /usr/local/etc/xray/.keys)
export publickey=$(awk -F': ' '/Password/ {print $2}' /usr/local/etc/xray/.keys)
export shortsid=$(awk -F': ' '/shortsid/ {print $2}' /usr/local/etc/xray/.keys)

# Получаем дату создания для main пользователя
main_creation_date=$(date '+%Y-%m-%d %H:%M:%S')

# Создаем файл конфигурации Xray с первым inbound для main
cat << EOF > /usr/local/etc/xray/config.json
{
    "log": {
        "loglevel": "warning"
    },
    "routing": {
        "domainStrategy": "IPIfNonMatch",
        "rules": [
            {
                "type": "field",
                "domain": [
                    "geosite:category-ads-all"
                ],
                "outboundTag": "block"
            }
        ]
    },
    "inbounds": [
        {
            "tag": "main",
            "listen": "0.0.0.0",
            "port": 443,
            "protocol": "vless",
            "settings": {
                "clients": [
                    {
                        "id": "$uuid",
                        "flow": "xtls-rprx-vision"
                    }
                ],
                "decryption": "none"
            },
            "streamSettings": {
                "network": "tcp",
                "security": "reality",
                "realitySettings": {
                    "show": false,
                    "dest": "ozon.ru:443",
                    "xver": 0,
                    "serverNames": [
                        "ozon.ru",
                        "www.ozon.ru"
                    ],
                    "privateKey": "$privatkey",
                    "minClientVer": "",
                    "maxClientVer": "",
                    "maxTimeDiff": 0,
                    "shortIds": [
                        "$shortsid"
                    ]
                }
            },
            "sniffing": {
                "enabled": true,
                "destOverride": [
                    "http",
                    "tls"
                ]
            },
            "metadata": {
                "subscription": "y",
                "created_date": "$main_creation_date"
            }
        }
    ],
    "outbounds": [
        {
            "protocol": "freedom",
            "tag": "direct"
        },
        {
            "protocol": "blackhole",
            "tag": "block"
        }
    ],
    "policy": {
        "levels": {
            "0": {
                "handshake": 3,
                "connIdle": 180
            }
        }
    }
}
EOF

# Функция для получения свободного порта
cat << 'SCRIPT' > /usr/local/bin/get_free_port
#!/bin/bash
start_port=10000
end_port=65000

for ((port=start_port; port<=end_port; port++)); do
    if ! ss -tuln | grep -q ":$port "; then
        if ! jq -e ".inbounds[] | select(.port == $port)" /usr/local/etc/xray/config.json > /dev/null 2>&1; then
            echo $port
            exit 0
        fi
    fi
done

echo "0"
exit 1
SCRIPT
chmod +x /usr/local/bin/get_free_port

# Исполняемый файл для списка клиентов
cat << 'SCRIPT' > /usr/local/bin/userlist
#!/bin/bash
tags=($(jq -r '.inbounds[].tag' /usr/local/etc/xray/config.json))

if [[ ${#tags[@]} -eq 0 ]]; then
    echo "Список клиентов пуст"
    exit 1
fi

echo "======================================================"
echo "Список клиентов:"
echo "======================================================"
for i in "${!tags[@]}"; do
    tag="${tags[$i]}"
    port=$(jq -r ".inbounds[$i].port" /usr/local/etc/xray/config.json)
    subscription=$(jq -r ".inbounds[$i].metadata.subscription // \"n/a\"" /usr/local/etc/xray/config.json)
    created_date=$(jq -r ".inbounds[$i].metadata.created_date // \"n/a\"" /usr/local/etc/xray/config.json)
    
    echo "$((i+1)). $tag"
    echo "   Порт: $port"
    echo "   Подписка: $subscription"
    echo "   Создан: $created_date"
    echo "------------------------------------------------------"
done
SCRIPT
chmod +x /usr/local/bin/userlist

# Исполняемый файл для ссылки основного пользователя
cat << 'SCRIPT' > /usr/local/bin/mainuser
#!/bin/bash
protocol=$(jq -r '.inbounds[0].protocol' /usr/local/etc/xray/config.json)
port=$(jq -r '.inbounds[0].port' /usr/local/etc/xray/config.json)
uuid=$(jq -r '.inbounds[0].settings.clients[0].id' /usr/local/etc/xray/config.json)
# ✅ ПРАВИЛЬНО: Password = публичный ключ для клиента (pbk)
pbk=$(awk -F': ' '/Password/ {print $2}' /usr/local/etc/xray/.keys)
sid=$(awk -F': ' '/shortsid/ {print $2}' /usr/local/etc/xray/.keys)
sni=$(jq -r '.inbounds[0].streamSettings.realitySettings.serverNames[0]' /usr/local/etc/xray/config.json)
ip=$(timeout 3 curl -4 -s icanhazip.com)
link="$protocol://$uuid@$ip:$port?security=reality&sni=$sni&fp=firefox&pbk=$pbk&sid=$sid&spx=/&type=tcp&flow=xtls-rprx-vision&encryption=none#main"
echo ""
echo "Ссылка для подключения:"
echo "$link"
echo ""
echo "QR-код:"
echo ${link} | qrencode -t ansiutf8
SCRIPT
chmod +x /usr/local/bin/mainuser

# Исполняемый файл для создания новых клиентов
cat << 'SCRIPT' > /usr/local/bin/newuser
#!/bin/bash
read -p "Введите имя пользователя: " username

if [[ -z "$username" || "$username" == *" "* ]]; then
    echo "Имя пользователя не может быть пустым или содержать пробелы. Попробуйте снова."
    exit 1
fi

# Проверяем существование пользователя
existing_tag=$(jq -r --arg tag "$username" '.inbounds[] | select(.tag == $tag) | .tag' /usr/local/etc/xray/config.json)
if [[ -n "$existing_tag" ]]; then
    echo "Пользователь с таким именем уже существует. Попробуйте снова."
    exit 1
fi

# Запрашиваем тип подписки
while true; do
    read -p "Подписка активна? (y/n): " subscription
    subscription=$(echo "$subscription" | tr '[:upper:]' '[:lower:]')
    if [[ "$subscription" == "y" || "$subscription" == "n" ]]; then
        break
    else
        echo "Ошибка: введите 'y' (да) или 'n' (нет)"
    fi
done

# Получаем свободный порт
port=$(get_free_port)
if [[ "$port" == "0" ]]; then
    echo "Не удалось найти свободный порт"
    exit 1
fi

# Генерируем новый UUID
uuid=$(xray uuid)

# Получаем текущую дату и время
creation_date=$(date '+%Y-%m-%d %H:%M:%S')

# Получаем ключи
privatkey=$(awk -F': ' '/PrivateKey/ {print $2}' /usr/local/etc/xray/.keys)
pbk=$(awk -F': ' '/Password/ {print $2}' /usr/local/etc/xray/.keys)
shortsid=$(awk -F': ' '/shortsid/ {print $2}' /usr/local/etc/xray/.keys)

# Создаем новый inbound с метаданными
new_inbound=$(cat <<EOF
{
    "tag": "$username",
    "listen": "0.0.0.0",
    "port": $port,
    "protocol": "vless",
    "settings": {
        "clients": [
            {
                "id": "$uuid",
                "flow": "xtls-rprx-vision"
            }
        ],
        "decryption": "none"
    },
    "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
            "show": false,
            "dest": "ozon.ru:443",
            "xver": 0,
            "serverNames": [
                "ozon.ru",
                "www.ozon.ru"
            ],
            "privateKey": "$privatkey",
            "minClientVer": "",
            "maxClientVer": "",
            "maxTimeDiff": 0,
            "shortIds": [
                "$shortsid"
            ]
        }
    },
    "sniffing": {
        "enabled": true,
        "destOverride": [
            "http",
            "tls"
        ]
    },
    "metadata": {
        "subscription": "$subscription",
        "created_date": "$creation_date"
    }
}
EOF
)

# Добавляем новый inbound в конфиг
jq --argjson new_inbound "$new_inbound" '.inbounds += [$new_inbound]' /usr/local/etc/xray/config.json > tmp.json && mv tmp.json /usr/local/etc/xray/config.json

systemctl restart xray

# Генерируем ссылку
protocol="vless"
sni="ozon.ru"
ip=$(curl -4 -s icanhazip.com)
link="$protocol://$uuid@$ip:$port?security=reality&sni=$sni&fp=firefox&pbk=$pbk&sid=$shortsid&spx=/&type=tcp&flow=xtls-rprx-vision&encryption=none#$username"

echo ""
echo "✅ Пользователь создан!"
echo "   Имя: $username"
echo "   Подписка: $subscription"
echo "   Дата создания: $creation_date"
echo ""
echo "Ссылка для подключения:"
echo "$link"
echo ""
echo "QR-код:"
echo ${link} | qrencode -t ansiutf8
SCRIPT
chmod +x /usr/local/bin/newuser

# Исполняемый файл для удаления клиентов
cat << 'SCRIPT' > /usr/local/bin/rmuser
#!/bin/bash
tags=($(jq -r '.inbounds[].tag' /usr/local/etc/xray/config.json))

if [[ ${#tags[@]} -eq 0 ]]; then
    echo "Нет клиентов для удаления."
    exit 1
fi

echo "Список клиентов:"
for i in "${!tags[@]}"; do
    tag="${tags[$i]}"
    port=$(jq -r ".inbounds[$i].port" /usr/local/etc/xray/config.json)
    echo "$((i+1)). $tag (порт: $port)"
done

read -p "Введите номер клиента для удаления: " choice

if ! [[ "$choice" =~ ^[0-9]+$ ]] || (( choice < 1 || choice > ${#tags[@]} )); then
    echo "Ошибка: номер должен быть от 1 до ${#tags[@]}"
    exit 1
fi

selected_tag="${tags[$((choice - 1))]}"

if [[ "$selected_tag" == "main" ]]; then
    echo "Нельзя удалить главного пользователя!"
    exit 1
fi

# Удаляем inbound
jq --arg tag "$selected_tag" 'del(.inbounds[] | select(.tag == $tag))' /usr/local/etc/xray/config.json > tmp && mv tmp /usr/local/etc/xray/config.json

systemctl restart xray

echo "Клиент $selected_tag удалён."
SCRIPT
chmod +x /usr/local/bin/rmuser

# Исполняемый файл для вывода списка пользователей и создания ссылок
cat << 'SCRIPT' > /usr/local/bin/sharelink
#!/bin/bash
tags=($(jq -r '.inbounds[].tag' /usr/local/etc/xray/config.json))

if [[ ${#tags[@]} -eq 0 ]]; then
    echo "Список клиентов пуст"
    exit 1
fi

echo "Список клиентов:"
for i in "${!tags[@]}"; do
    tag="${tags[$i]}"
    port=$(jq -r ".inbounds[$i].port" /usr/local/etc/xray/config.json)
    echo "$((i+1)). $tag (порт: $port)"
done

read -p "Выберите клиента: " client

if ! [[ "$client" =~ ^[0-9]+$ ]] || (( client < 1 || client > ${#tags[@]} )); then
    echo "Ошибка: номер должен быть от 1 до ${#tags[@]}"
    exit 1
fi

selected_index=$((client - 1))
selected_tag="${tags[$selected_index]}"

protocol=$(jq -r ".inbounds[$selected_index].protocol" /usr/local/etc/xray/config.json)
port=$(jq -r ".inbounds[$selected_index].port" /usr/local/etc/xray/config.json)
uuid=$(jq -r ".inbounds[$selected_index].settings.clients[0].id" /usr/local/etc/xray/config.json)
# ✅ ПРАВИЛЬНО: Password = публичный ключ для клиента (pbk)
pbk=$(awk -F': ' '/Password/ {print $2}' /usr/local/etc/xray/.keys)
sid=$(awk -F': ' '/shortsid/ {print $2}' /usr/local/etc/xray/.keys)
sni=$(jq -r ".inbounds[$selected_index].streamSettings.realitySettings.serverNames[0]" /usr/local/etc/xray/config.json)
ip=$(curl -4 -s icanhazip.com)
link="$protocol://$uuid@$ip:$port?security=reality&sni=$sni&fp=firefox&pbk=$pbk&sid=$sid&spx=/&type=tcp&flow=xtls-rprx-vision&encryption=none#$selected_tag"
echo ""
echo "Ссылка для подключения:"
echo "$link"
echo ""
echo "QR-код:"
echo ${link} | qrencode -t ansiutf8
SCRIPT
chmod +x /usr/local/bin/sharelink

# Новая команда для просмотра детальной информации о пользователе
cat << 'SCRIPT' > /usr/local/bin/userinfo
#!/bin/bash
tags=($(jq -r '.inbounds[].tag' /usr/local/etc/xray/config.json))

if [[ ${#tags[@]} -eq 0 ]]; then
    echo "Список клиентов пуст"
    exit 1
fi

echo "Список клиентов:"
for i in "${!tags[@]}"; do
    tag="${tags[$i]}"
    port=$(jq -r ".inbounds[$i].port" /usr/local/etc/xray/config.json)
    echo "$((i+1)). $tag (порт: $port)"
done

read -p "Выберите клиента для просмотра информации: " client

if ! [[ "$client" =~ ^[0-9]+$ ]] || (( client < 1 || client > ${#tags[@]} )); then
    echo "Ошибка: номер должен быть от 1 до ${#tags[@]}"
    exit 1
fi

selected_index=$((client - 1))
selected_tag="${tags[$selected_index]}"

# Получаем всю информацию
port=$(jq -r ".inbounds[$selected_index].port" /usr/local/etc/xray/config.json)
protocol=$(jq -r ".inbounds[$selected_index].protocol" /usr/local/etc/xray/config.json)
uuid=$(jq -r ".inbounds[$selected_index].settings.clients[0].id" /usr/local/etc/xray/config.json)
subscription=$(jq -r ".inbounds[$selected_index].metadata.subscription // \"n/a\"" /usr/local/etc/xray/config.json)
created_date=$(jq -r ".inbounds[$selected_index].metadata.created_date // \"n/a\"" /usr/local/etc/xray/config.json)

echo ""
echo "======================================================"
echo "Информация о пользователе: $selected_tag"
echo "======================================================"
echo "Протокол: $protocol"
echo "Порт: $port"
echo "UUID: $uuid"
echo "Подписка: $subscription"
echo "Дата создания: $created_date"
echo "======================================================"
SCRIPT
chmod +x /usr/local/bin/userinfo

# Новая команда для изменения статуса подписки
cat << 'SCRIPT' > /usr/local/bin/togglesub
#!/bin/bash
tags=($(jq -r '.inbounds[].tag' /usr/local/etc/xray/config.json))

if [[ ${#tags[@]} -eq 0 ]]; then
    echo "Список клиентов пуст"
    exit 1
fi

echo "Список клиентов:"
for i in "${!tags[@]}"; do
    tag="${tags[$i]}"
    port=$(jq -r ".inbounds[$i].port" /usr/local/etc/xray/config.json)
    subscription=$(jq -r ".inbounds[$i].metadata.subscription // \"n/a\"" /usr/local/etc/xray/config.json)
    echo "$((i+1)). $tag (порт: $port, подписка: $subscription)"
done

read -p "Выберите клиента для изменения подписки: " client

if ! [[ "$client" =~ ^[0-9]+$ ]] || (( client < 1 || client > ${#tags[@]} )); then
    echo "Ошибка: номер должен быть от 1 до ${#tags[@]}"
    exit 1
fi

selected_index=$((client - 1))
selected_tag="${tags[$selected_index]}"
current_sub=$(jq -r ".inbounds[$selected_index].metadata.subscription // \"n\"" /usr/local/etc/xray/config.json)

# Переключаем подписку
if [[ "$current_sub" == "y" ]]; then
    new_sub="n"
else
    new_sub="y"
fi

# Обновляем конфиг
jq ".inbounds[$selected_index].metadata.subscription = \"$new_sub\"" /usr/local/etc/xray/config.json > tmp.json && mv tmp.json /usr/local/etc/xray/config.json

echo ""
echo "✅ Подписка пользователя $selected_tag изменена: $current_sub → $new_sub"
SCRIPT
chmod +x /usr/local/bin/togglesub

systemctl restart xray

echo "Xray-core успешно установлен"
mainuser

# Создаем файл с подсказками
cat << 'EOF' > $HOME/help

Команды для управления пользователями Xray:

    mainuser - выводит ссылку для подключения основного пользователя
    newuser - создает нового пользователя на отдельном порту (с указанием подписки)
    rmuser - удаление пользователей
    sharelink - выводит список пользователей и позволяет создать для них ссылки
    userlist - выводит список клиентов с портами, подписками и датами создания
    userinfo - показывает детальную информацию о выбранном пользователе
    togglesub - переключает статус подписки пользователя (y/n)

Особенности:
    • Каждый пользователь на отдельном порту (main на 443, остальные 10000-65000)
    • Общие ключи Reality для всех (безопасно!)
    • Уникальный UUID для каждого
    • Отслеживание статуса подписки (y/n)
    • Дата создания ключа
    • Легко отслеживать трафик по портам

Файл конфигурации:
    /usr/local/etc/xray/config.json

Ключи Reality:
    /usr/local/etc/xray/.keys
    
Формат ключей xray x25519:
    PrivateKey - приватный ключ для сервера (в config.json)
    Password - публичный ключ для клиента (pbk в ссылке)
    Hash32 - не используется

Команды:
    systemctl restart xray          # перезагрузка
    systemctl status xray           # статус
    journalctl -u xray -f           # логи в реальном времени

Мониторинг трафика:
    ss -tn | grep :10001            # соединения конкретного порта
    netstat -an | grep :10001       # альтернатива
    iftop -i eth0 -f "port 10001"   # детальный мониторинг

Проверка ключей:
    cat /usr/local/etc/xray/.keys   # просмотр всех ключей

EOF

echo ""
echo "Справка сохранена в ~/help"
echo ""
