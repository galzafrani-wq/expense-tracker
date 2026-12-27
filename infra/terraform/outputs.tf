output "public_ip" {
  description = "Elastic IP of the k3s server (the app will be served here)"
  value       = aws_eip.k3s.public_ip
}

output "ssh_command" {
  description = "SSH into the server"
  value       = "ssh ubuntu@${aws_eip.k3s.public_ip}"
}

output "fetch_kubeconfig_command" {
  description = "Copy the kubeconfig to your machine so you can use kubectl locally"
  value       = "ssh ubuntu@${aws_eip.k3s.public_ip} 'sudo cat /etc/rancher/k3s/k3s.yaml' | sed 's/127.0.0.1/${aws_eip.k3s.public_ip}/' > ~/.kube/expense-tracker.yaml"
}

output "instance_id" {
  description = "EC2 instance ID (useful for SSM: aws ssm start-session --target <id>)"
  value       = aws_instance.k3s.id
}
