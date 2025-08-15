#!/bin/bash
set -e 

# --- 1. Install Dependencies and AWS CLI ---
echo "Installing dependencies (unzip)..."
dnf install -y unzip

echo "Installing AWS CLI v2 using official installer..."
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
unzip awscliv2.zip
./aws/install
rm -rf awscliv2.zip aws # Clean up installer files


# --- 2. EAP Configuration Paths ---
STANDALONE_XML_PATH="/etc/opt/rh/eap7/wildfly/standalone/standalone.xml"
STANDALONE_CONF_PATH="/opt/rh/eap7/root/usr/share/wildfly/bin/standalone.conf"
ADD_USER_SCRIPT_PATH="/opt/rh/eap7/root/usr/share/wildfly/bin/add-user.sh"
EAP_LOG_FILE="/opt/rh/eap7/wildfly/standalone/log/server.log"

# --- 3. Configure EAP (while service is stopped) ---
echo "Configuring EAP..."
# Bind addresses
sed -i 's/jboss.bind.address.management:127.0.0.1/jboss.bind.address.management:0.0.0.0/g' $STANDALONE_XML_PATH
sed -i 's/jboss.bind.address:127.0.0.1/jboss.bind.address:0.0.0.0/g' $STANDALONE_XML_PATH

# JVM heap size
if [ -n "${heap_size}" ]; then
    sed -i "s/-Xms[0-9]*[mMgG]/-Xms${heap_size}/g" $STANDALONE_CONF_PATH
    sed -i "s/-Xmx[0-9]*[mMgG]/-Xmx${heap_size}/g" $STANDALONE_CONF_PATH
fi

# --- 4. Enable and Start EAP Service ---
echo "Enabling and starting EAP service..."
systemctl enable eap7-standalone.service
systemctl start eap7-standalone.service

# --- 5. Wait for EAP to be fully ready ---
echo "Waiting for EAP management interface to be ready..."
for i in {1..12}; do
    if [ -f "$EAP_LOG_FILE" ] && grep -q "Http management interface listening" "$EAP_LOG_FILE"; then
        echo "EAP management interface is ready."
        break
    fi
    echo "Still waiting... ($i/12)"
    sleep 5
done

# --- 6. Add Management User ---
SECRET_ARN="${secret_arn}"
ADMIN_USER="${admin_user}"

if [ -n "$ADMIN_USER" ] && [ -n "$SECRET_ARN" ]; then
    echo "Attempting to add user '$ADMIN_USER'..."
    REGION=$(curl -s http://169.254.169.254/latest/meta-data/placement/region)
    ADMIN_PASSWORD=$(aws secretsmanager get-secret-value --secret-id "$SECRET_ARN" --region "$REGION" --query SecretString --output text)

    if [ $? -eq 0 ] && [ -n "$ADMIN_PASSWORD" ]; then
        "$ADD_USER_SCRIPT_PATH" -u "$ADMIN_USER" -p "$ADMIN_PASSWORD" -g "ManagementRealm" -s
        if [ $? -eq 0 ]; then
            echo "User '$ADMIN_USER' added successfully."
        else
            echo "Error: Failed to add user '$ADMIN_USER'." >&2
        fi
    else
        echo "Error: Could not retrieve password from Secrets Manager." >&2
    fi
fi

# --- 7. Deploy Application WAR file ---

if [[ "${app_s3_uri}" == s3://* ]]; then
    echo "Deploying application from S3 URI: ${app_s3_uri}"

    WAR_FILE_NAME=$(basename "${app_s3_uri}")
    DEPLOY_PATH="/opt/rh/eap7/root/usr/share/wildfly/standalone/deployments/$WAR_FILE_NAME"

    echo "Downloading WAR to $DEPLOY_PATH"
    aws s3 cp "${app_s3_uri}" "$DEPLOY_PATH"

    echo "Deployment successful: $WAR_FILE_NAME"
else
    echo "No valid S3 URI provided. Skipping deployment."
fi
